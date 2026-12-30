import Foundation
import CoreModels
import CoreNetworking

/// Per authenticated provider. Long-lived presentation facts are never playback evidence.
private actor JellyfinFilePresentations {
    final class Facts: Sendable {
        let defaultSourceID: String
        let versions: [MediaVersion]
        let mediaInfo: MediaSourceMetadata?
        let files: [String: File]
        init(defaultSourceID: String, versions: [MediaVersion], mediaInfo: MediaSourceMetadata?, files: [String: File]) {
            self.defaultSourceID = defaultSourceID
            self.versions = versions
            self.mediaInfo = mediaInfo
            self.files = files
        }

        struct File: Sendable {
            let container: String?
            let tag: String?
        }

        func covers(_ source: MediaSourceInfo) -> Bool {
            guard let id = source.Id, source.MediaStreams?.isEmpty == false else { return false }
            return id == defaultSourceID || versions.contains { $0.playbackMediaSourceID == id }
        }
    }

    struct Handoff: Sendable {
        let detail: BaseItemDto
        let facts: Facts
        let expires: ContinuousClock.Instant
        let canReuseInventory: Bool
    }

    private var pending: [String: Handoff] = [:]
    private var prepared: (revision: String, facts: Facts, expires: ContinuousClock.Instant)?
    private let cache = NSCache<NSString, Facts>()
    init() { cache.countLimit = 64 }

    func hasHandoff(_ id: String) -> Bool {
        guard let existing = pending[id] else { return false }
        return existing.expires > .now
    }

    func prepare(_ facts: Facts, revision: String) {
        guard !Task.isCancelled else { return }
        prepared = (revision, facts, .now.advanced(by: .seconds(30)))
    }

    /// Only a fresh catalog read may claim these facts, never negotiation itself.
    func preparedFacts(for revision: String) -> Facts? {
        guard let prepared, prepared.expires > .now else { prepared = nil; return nil }
        guard prepared.revision == revision else { return nil }
        return prepared.facts
    }

    func take(_ id: String) -> Handoff? {
        guard let value = pending.removeValue(forKey: id), value.expires > .now else { return nil }
        return value
    }

    func stage(_ detail: BaseItemDto, facts: Facts, previous: Handoff? = nil) {
        let preparedExpiry = prepared?.facts === facts ? prepared?.expires : nil
        if prepared?.facts === facts { prepared = nil }
        pending = pending.filter { $0.value.expires > .now }
        if pending.count >= 16, let oldest = pending.min(by: { $0.value.expires < $1.value.expires }) {
            pending.removeValue(forKey: oldest.key)
        }
        pending[detail.Id] = Handoff(
            detail: detail, facts: facts,
            expires: previous?.expires ?? preparedExpiry ?? .now.advanced(by: .seconds(30)),
            canReuseInventory: previous == nil
        )
    }

    func facts(for revision: String) -> Facts? { cache.object(forKey: revision as NSString) }
    func remove(_ revision: String) { cache.removeObject(forKey: revision as NSString) }
    func remember(_ revision: String, facts: Facts) {
        cache.setObject(facts, forKey: revision as NSString)
    }
}

extension JellyfinProvider: MediaTagProviding {}

extension JellyfinProvider: PlaybackInventoryPreparing {
    @discardableResult
    public func preparePlaybackInventory(
        id: String, kind: MediaItemKind
    ) async throws -> PreparedPlaybackInventory? {
        guard self.kind == .jellyfin, kind == .movie || kind == .episode,
              !id.isEmpty, !(await filePresentations.hasHandoff(id)) else { return nil }
        try Task.checkCancellation()
        let dto = try await client.presentationItem(userID: session.userID, id: id)
        try Task.checkCancellation()
        guard dto.Id == id, dto.Type == (kind == .movie ? "Movie" : "Episode"),
              dto.PlayAccess == nil || dto.PlayAccess == "Full",
              dto.IsPlaceHolder != true, dto.LocationType != "Virtual", !dto.isIndexedSingleVideoFile else { return nil }
        guard let revision = filePresentationRevision(dto) else {
            // A pointer without an ETag can still report unavailability, but its
            // files cannot be safely cached for a later Play.
            if kind == .movie, dto.Path?.lowercased().hasSuffix(".strm") == true {
                _ = try await playbackSources(id: id, revision: nil, onlyIfIdle: true)
            }
            return nil
        }
        guard let facts = try await inventoryFacts(id: id, revision: revision, preparing: true) else { return nil }
        return PreparedPlaybackInventory(
            versions: facts.versions, defaultSourceID: facts.defaultSourceID
        ) { sourceID in
            guard let file = facts.files[sourceID] else { return nil }
            return preparedFileLocator(itemID: id, sourceID: sourceID, file: file)
        }
    }

    private func preparedFileLocator(
        itemID: String, sourceID: String, file: JellyfinFilePresentations.Facts.File
    ) -> AuthenticatedHTTPPlaybackLocator? {
        // Negotiation reduces a list such as "mov,mp4,m4a" to one name.
        guard let container = file.container?.lowercased(), !container.isEmpty,
              !container.contains(","), !["iso", "hls", "m3u8"].contains(container) else { return nil }
        do {
            return try directFileLocator(
                itemID: itemID, sourceID: sourceID, container: file.container, tag: file.tag,
                playSessionID: nil, purpose: .mediaStream
            )
        } catch {
            PlozzLog.playback.debug("The original file could not be prepared.")
            return nil
        }
    }
}

extension JellyfinProvider: ServerProfilePhotoProviding {
    public func currentProfilePhoto() async throws -> ServerProfilePhoto? {
        try await client.currentProfilePhoto(userID: session.userID)
    }
}

/// `MediaProvider` conformer for the shared Jellyfin/Emby MediaBrowser API.
///
/// Holds an authenticated `JellyfinClient` and maps Jellyfin DTOs onto the
/// provider-agnostic `CoreModels` types. Feature modules depend only on
/// `MediaProvider`; this is the single place Jellyfin specifics live.
public struct JellyfinProvider: CompleteWatchHistoryProviding, DownloadVersionBatchProviding, LibraryCatalogCandidateProviding, ServerRatingsProviding, SeriesResumeProviding, SeriesIdentityProviding, SeriesPremiereProviding, AuthenticatedHTTPOriginProviding, ServerAddressUpdating, EpisodeListingEvidenceProviding {
    public var playbackInventoryRequiresEnrichment: Bool { true }

    public let kind: ProviderKind
    public let session: UserSession
    public let trackerWatchHistory: TrackerWatchHistory?
    public let accountID: String
    public let credentialRevision: CredentialRevision
    let client: JellyfinClient
    let homeDismissals: JellyfinHomeDismissals?
    let libraryRequests = JellyfinDiscoveryRequests<[MediaLibrary]>()
    private let specials = SeriesSpecialsIndex()
    private static let catalogSearchWidth = 4
    private let catalogSearchLimit = ConcurrencyLimiter(limit: Self.catalogSearchWidth)
    let collectionLibraryCache = MediaBrowserCollectionLibraryCache()
    let videoPlaylistCache = VideoPlaylistSnapshotCache()
    let liveTVLeases = JellyfinLiveTVLeaseStore()
    private let serverRatingsReader = JellyfinServerRatings()
    let themeArchiveResolver: @Sendable (String?) async -> URL?
    private let catalogSchedule: (@Sendable (MediaItem, Bool) async -> [UpcomingEpisode])?
    private let authenticatedStreamProber: (any AuthenticatedHTTPStreamProbing)?
    private let probeDescriptors: MediaBrowserProbeDescriptorStore
    private let filePresentations = JellyfinFilePresentations()
    private let inventoryReads = JellyfinDiscoveryRequests<JellyfinFilePresentations.Facts?>()
    private let hybridEngineEnabled: Bool
    public var authenticatedHTTPOrigin: URL { client.baseURL }

    private var connectionAddresses: [URL] { client.addressResolver?.addresses ?? [session.server.baseURL] }

    public func updateServerAddresses(_ alternatives: [URL]) {
        client.addressResolver?.updateAlternatives(Self.addresses(for: session.server, manual: alternatives))
    }

    private static func addresses(for server: MediaServer, manual: [URL]) -> [URL] {
        manual + (server.provider == .emby ? server.connectionURLs ?? [server.baseURL] : [])
    }

    public func resolveAuthenticatedHTTPOrigin() async throws -> URL {
        try await client.addressResolver?.resolved() ?? client.baseURL
    }

    public func resolveAuthenticatedHTTPToken(stored: String) async throws -> String {
        try await client.embyConnectionToken?.resolve() ?? stored
    }

    public init(
        session: UserSession,
        accountID: String? = nil,
        credentialRevision: CredentialRevision = CredentialRevision(),
        localMediaContext: LocalMediaContext? = nil,
        trackerWatchHistory: TrackerWatchHistory? = nil,
        durableStore: DurableLocalStateStore? = nil,
        http: HTTPClient = URLSessionHTTPClient(),
        interactiveHTTP: HTTPClient? = nil,
        embyConnectionToken: (@Sendable () async throws -> String)? = nil,
        hybridEngineEnabled: Bool = false,
        authenticatedStreamProber: (any AuthenticatedHTTPStreamProbing)? = nil,
        addressProbe: any HTTPClient = URLSessionHTTPClient(session: .plozzDiscovery),
        playbackRequests: PlaybackInfoRequestCoordinator = .shared,
        catalogSchedule: (@Sendable (MediaItem, Bool) async -> [UpcomingEpisode])? = nil,
        themeArchiveResolver: @escaping @Sendable (String?) async -> URL? = {
            await ThemeMusicArchive.resolvedURL(tvdbID: $0)
        }

    ) {
        precondition(session.server.provider.usesMediaBrowserAPI)
        self.kind = session.server.provider
        self.session = session
        self.trackerWatchHistory = trackerWatchHistory
        self.accountID = accountID ?? session.server.id
        self.credentialRevision = credentialRevision
        homeDismissals = localMediaContext.flatMap { context in
            durableStore.map { JellyfinHomeDismissals(context: context, session: session, store: $0) }
        }
        self.themeArchiveResolver = themeArchiveResolver
        self.catalogSchedule = catalogSchedule
        self.authenticatedStreamProber = authenticatedStreamProber
        self.hybridEngineEnabled = hybridEngineEnabled
        self.probeDescriptors = MediaBrowserProbeDescriptorStore()
        let device = JellyfinDeviceProfile(deviceID: session.deviceID)
        self.client = JellyfinClient(
            baseURL: session.server.baseURL,
            deviceProfile: device,
            providerKind: session.server.provider,
            token: embyConnectionToken == nil ? session.accessToken : nil,
            http: http,
            interactiveHTTP: interactiveHTTP,
            embyConnectionToken: embyConnectionToken,
            capabilityProfile: .detected(hybridEngineEnabled: hybridEngineEnabled),
            serverID: session.server.id,
            alternateURLs: Self.addresses(for: session.server, manual: session.server.alternateConnectionURLs ?? []),
            addressProbe: addressProbe,
            playbackRequests: playbackRequests
        )
    }

    // MARK: Browsing

    /// Locality belongs to the reachable route, not the saved primary address.
    public var connectionLocality: SourceLocality {
        if let resolver = client.addressResolver {
            return resolver.confirmed.map { SourceLocalityClassifier.classify(url: $0) } ?? .unknown
        }
        guard client.hasConfirmedReachableConnection else { return .unknown }
        return SourceLocalityClassifier.classify(url: client.baseURL)
    }

    public func libraries() async throws -> [MediaLibrary] {
        try await libraryRequests.run(key: session.userID) {
            try await loadLibraries()
        }
    }

    private func loadLibraries() async throws -> [MediaLibrary] {
        var libraries = try await client.userViews(userID: session.userID).map { dto in
            MediaLibrary(
                id: dto.Id,
                title: dto.Name ?? "Library",
                kind: libraryKind(for: dto),
                // A view with no name of its own gets ours, so it is copy.
                synthesizedName: dto.Name == nil ? .generic : nil,
                imageURL: Self.imageURL(for: dto, kind: .primary, maxWidth: 400, client: client),
                isMusic: dto.CollectionType == "music"
            )
        }
        if !libraries.contains(where: { $0.kind == .collection }),
           libraries.contains(where: { $0.kind == .movie || $0.kind == .series }) {
            libraries.append(MediaLibrary(
                id: collectionDirectoryID, title: "Collections", kind: .collection, synthesizedName: .collections
            ))
        }
        let probes = libraries.enumerated().filter { $0.element.kind == .collection }
            .map { (index: $0.offset, id: $0.element.id) }
        let availability = try await withThrowingTaskGroup(of: (Int, Bool?).self) { group in
            try Task.checkCancellation()
            var next = min(4, probes.count)
            for probe in probes.prefix(next) {
                group.addTask { (probe.index, try await collectionAvailability(in: probe.id)) }
            }
            var result: [Int: Bool] = [:]
            for try await (index, available) in group {
                try Task.checkCancellation()
                if let available { result[index] = available }
                if next < probes.count {
                    let probe = probes[next]
                    next += 1
                    group.addTask { (probe.index, try await collectionAvailability(in: probe.id)) }
                }
            }
            return result
        }
        for (index, available) in availability {
            libraries[index].hasCollections = available
        }
        return libraries
    }

    private func collectionAvailability(in libraryID: String) async throws -> Bool? {
        do {
            return try await collectionDirectoryHasItems(in: libraryID)
        } catch {
            let failure = (error as? AppError) ?? .invalidResponse
            if Task.isCancelled || error is CancellationError || failure == .cancelled {
                throw CancellationError()
            }
            PlozzLog.networking.error(
                "Collection availability failed provider=\(kind.rawValue) error=\(HandoffDiagnostics.errorCode(failure))"
            )
            return nil
        }
    }

    public func libraryHubs(libraryID: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection] {
        guard kind == .movie else { return [] }
        let recommendations = try await client.movieRecommendations(
            userID: session.userID, parentID: libraryID, limit: limit
        )
        return recommendationSections(recommendations, limit: limit, forHome: false)
    }

    private func recommendationSections(
        _ recommendations: [MovieRecommendationDto], limit: Int, forHome: Bool
    ) -> [LibrarySection] {
        var slots: [String: Int] = [:]
        return recommendations.compactMap { recommendation in
            let slot = slots[recommendation.RecommendationType, default: 0]
            slots[recommendation.RecommendationType] = slot + 1
            let items = (recommendation.Items ?? []).map(map(item:))
            guard !items.isEmpty else { return nil }
            let subject = recommendation.BaselineItemName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title: String
            let localizedTitle: LocalizedStringResource
            switch (recommendation.RecommendationType, subject) {
            case ("SimilarToRecentlyPlayed", let subject?) where !subject.isEmpty,
                 ("SimilarToLikedItem", let subject?) where !subject.isEmpty:
                title = "More like \(subject)"
                localizedTitle = LocalizedStringResource(
                    "More like \(subject)",
                    comment: "Concise heading for movies similar to another movie. The placeholder is the server-provided movie title; do not translate the title."
                )
            case ("HasDirectorFromRecentlyPlayed", _), ("HasLikedDirector", _):
                title = "More from directors you like"
                localizedTitle = "More from directors you like"
            case ("HasActorFromRecentlyPlayed", _), ("HasLikedActor", _):
                title = "More with actors you like"
                localizedTitle = "More with actors you like"
            default:
                title = "Suggested movies"
                localizedTitle = "Suggested movies"
            }
            return LibrarySection(
                id: forHome ? "recommendation:\(recommendation.RecommendationType):\(slot)"
                    : (recommendation.CategoryId ?? "\(recommendation.RecommendationType):\(subject ?? "")"),
                title: title,
                localizedTitle: localizedTitle,
                items: Array(items.prefix(limit)),
                isHomeDefault: forHome ? false : nil,
                // Emby reshuffles this endpoint without a continuation cursor.
                browseID: kind == .emby ? nil
                    : "\(recommendation.RecommendationType):\(recommendation.CategoryId ?? subject ?? "")"
            )
        }
    }

    public func homeHubs(
        libraryID: String, kind: MediaItemKind, limit: Int, includeUnpromoted: Bool
    ) async throws -> [LibrarySection] {
        guard kind == .movie else { return [] }
        let recommendations = try await client.movieRecommendations(
            userID: session.userID, parentID: libraryID, limit: limit
        )
        return recommendationSections(recommendations, limit: limit, forHome: true)
    }

    public func completeWatchHistory() async throws -> [MediaItem] {
        let outcome = try await continueWatchingDTOs(limit: .max, parentID: nil, forHome: true)
        if let error = outcome.firstError { throw error }
        guard outcome.items.allSatisfy({ $0.Type?.isEmpty == false }) else { throw AppError.invalidResponse }
        return outcome.items.map(historyItem)
    }

    public func homeContinueWatching(
        limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool
    ) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        guard separateNextUp else {
            return try await historyItems(limit: limit, inLibraries: libraryIDs, forHome: true)
        }
        let parents: [String?] = libraryIDs.map {
            $0.filter { $0 != collectionDirectoryID }.map(Optional.some)
        } ?? [nil]
        var items: [MediaItem] = []
        var seen = Set<String>()
        let dismissals = try homeDismissals?.snapshot() ?? .init()
        for parentID in parents {
            try Task.checkCancellation()
            let resume = try await client.resumeItems(
                userID: session.userID, limit: dismissals.fetchLimit(limit), parentID: parentID
            )
            let available = try await availableHistory(resume)
            items += available.filter { dismissals.admits($0) && seen.insert($0.Id).inserted }.compactMap { dto in
                let item = historyItem(dto)
                guard ContinueWatchingPolicy.admits(item) else { return nil }
                return parentID.map { item.taggingLibrary($0) } ?? item
            }
        }
        let ordered = orderedByEffectiveRecency(items)
        return limit == .max ? ordered : Array(ordered.prefix(limit))
    }

    public func homeNextUp(libraryID: String, limit: Int) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        let dismissals = try homeDismissals?.snapshot() ?? .init()
        let items = try await client.nextUpItems(
            userID: session.userID, limit: dismissals.fetchLimit(limit), parentID: libraryID
        )
        let available = try await availableHistory(items)
        let visible = available.lazy.filter(dismissals.admits).map(historyItem).filter(ContinueWatchingPolicy.admits)
        return Array(visible.prefix(limit))
    }

    private func availableHistory(_ items: [BaseItemDto], refresh: Bool = false) async throws -> [BaseItemDto] {
        guard kind == .jellyfin, items.contains(where: { $0.Remux != nil }) else { return items }
        let upcoming = try await catalogPreviews(items, refresh: refresh)
        return items.filter { upcoming[$0.Id] == nil && !$0.isUnavailableCatalogEpisode }
    }

    /// Continue Watching = in-progress items (`/Items/Resume`) followed by the
    /// next unwatched episode of series the user has progressed through
    /// (`/Shows/NextUp`). Jellyfin splits these across two endpoints, whereas
    /// Plex's `/library/onDeck` returns both in one feed — fetching both here
    /// restores parity so a series doesn't vanish from Continue Watching the
    /// moment you finish an episode.
    ///
    /// Resume and NextUp run concurrently and fail independently: one successful
    /// nonempty feed is still useful when the other endpoint is unavailable.
    /// An empty companion feed must not hide a failed request. Results are deduped by id and
    /// ordered by effective recency. `Int.max` drains both feeds through bounded
    /// HTTP pages and deliberately applies no final cap.
    public func continueWatching(limit: Int) async throws -> [MediaItem] {
        try await continueWatching(limit: limit, includeSeriesRecency: true)
    }

    public func continueWatching(limit: Int, includeSeriesRecency: Bool) async throws -> [MediaItem] {
        try await historyItems(limit: limit, includeSeriesRecency: includeSeriesRecency, forHome: false)
    }

    private func historyItems(limit: Int, includeSeriesRecency: Bool, forHome: Bool) async throws -> [MediaItem] {
        let outcome = try await continueWatchingDTOs(limit: limit, parentID: nil, forHome: forHome)
        guard outcome.successfulEndpointCount > 0,
              !outcome.items.isEmpty || outcome.firstError == nil else {
            throw outcome.firstError ?? AppError.invalidResponse
        }
        let merged = outcome.items
        var seriesDates: [String: Date] = [:]
        if includeSeriesRecency {
            seriesDates = try await seriesLastPlayedDatesBestEffort(for: merged)
        }
        // Stamp NextUp recency BEFORE capping: a just-finished show's next episode
        // must be able to survive the `limit` cut on its stamped recency rather than
        // being dropped merely because in-progress Resume items filled the limit
        // first (r6-jf-precap).
        let stamped = merged.map { stampingSeriesRecency(historyItem($0), using: seriesDates) }
        logContinueWatchingFeed(merged, endpoint: "Items/Resume + Shows/NextUp")
        let ordered = orderedByEffectiveRecency(forHome ? stamped.filter(ContinueWatchingPolicy.admits) : stamped)
        return limit == Int.max ? ordered : Array(ordered.prefix(limit))
    }

    public func resumeEpisode(inSeries seriesID: String) async throws -> MediaItem? {
        guard !seriesID.isEmpty else { throw AppError.invalidResponse }
        let outcome = try await continueWatchingDTOs(
            limit: .max, parentID: seriesID, seriesID: seriesID
        )
        guard outcome.successfulEndpointCount > 0,
              !outcome.items.isEmpty || outcome.firstError == nil else {
            throw outcome.firstError ?? AppError.invalidResponse
        }
        let episodes = outcome.items.filter { $0.Type == "Episode" && $0.SeriesId == seriesID }
        // Keep the same recency ordering as Home, including rewatching and
        // servers that omit LastPlayedDate on their next-up episode.
        let dates = try await seriesLastPlayedDatesBestEffort(for: episodes)
        let stamped = episodes.map(map(item:)).map { stampingSeriesRecency($0, using: dates) }
        return orderedByEffectiveRecency(stamped).first
    }

    public func firstEpisodeAirDate(inSeries seriesID: String) async throws -> Date? {
        let episode = try await client.firstSeasonEpisode(userID: session.userID, seriesID: seriesID)
        guard let episode, episode.Type == "Episode", episode.SeriesId == seriesID,
              episode.ParentIndexNumber == 1, episode.IndexNumber == 1,
              episode.LocationType == "FileSystem" else { return nil }
        return MediaItem.calendarDayReleaseDate(snapping: Self.parseDate(episode.PremiereDate))
    }

    public func seriesProviderIDs(for seriesIDs: [String]) async throws -> [String: [String: String]] {
        let series = try await client.seriesMetadata(
            userID: session.userID, seriesIDs: seriesIDs, includeUserData: false
        )
        return Dictionary(
            series.filter { $0.Type == "Series" }.map { ($0.Id, $0.ProviderIds ?? [:]) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Records the resume feed exactly as Jellyfin returned it, before mapping.
    ///
    /// Continue Watching here is `Items/Resume` *plus* `Shows/NextUp`, so the row
    /// deliberately contains titles that are not in progress at all — next-episode
    /// suggestions with no playback position. That is by design, and it is also a
    /// reason the row can look out of step with what another client shows. Only
    /// the raw feed distinguishes "the server said so" from "we got it wrong".
    /// Gated and free when off.
    private func logContinueWatchingFeed(_ items: [BaseItemDto], endpoint: String) {
        guard ContinueWatchingDiagnostics.isEnabled else { return }
        let rows = items.map { item in
            ContinueWatchingDiagnostics.ServerRow(
                id: item.Id,
                kind: item.Type ?? "nil",
                title: [item.SeriesName, item.Name].compactMap { $0 }.joined(separator: " – "),
                viewOffsetMS: item.UserData?.PlaybackPositionTicks.map { Int($0 / 10_000) },
                durationMS: item.RunTimeTicks.map { Int($0 / 10_000) },
                viewCount: item.UserData?.Played == true ? 1 : 0,
                lastViewedAt: item.UserData?.LastPlayedDate.flatMap(Self.parseJellyfinDate)
            )
        }
        ContinueWatchingDiagnostics.emit(
            ContinueWatchingDiagnostics.serverFeedLine(
                provider: "jellyfin",
                accountID: accountID,
                endpoint: endpoint,
                rows: rows
            )
        )
    }

    private static func parseJellyfinDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    /// Orders Continue Watching items by **effective recency** before any cap is
    /// applied: timestamped items (in-progress Resume, plus NextUp suggestions the
    /// provider stamped with their series' recency) first, most-recent first;
    /// untimestamped items after, in arrival order (Resume before NextUp). The sort
    /// is stable — equal timestamps and the untimestamped tail keep their original
    /// order — so capping to `limit` keeps the genuinely most-recent items instead
    /// of dropping a just-finished show's next episode just because Resume happened
    /// to fill the limit first.
    private func orderedByEffectiveRecency(_ items: [MediaItem]) -> [MediaItem] {
        items.enumerated().sorted { lhs, rhs in
            switch (lhs.element.lastPlayedAt, rhs.element.lastPlayedAt) {
            case let (l?, r?):
                return l == r ? lhs.offset < rhs.offset : l > r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    private struct ContinueWatchingDTOOutcome {
        let items: [BaseItemDto]
        let successfulEndpointCount: Int
        let firstError: AppError?
    }

    private func historyItem(_ dto: BaseItemDto) -> MediaItem {
        ContinueWatchingPolicy.serverMember(map(item: dto))
    }

    /// Fetches the two server-owned Continue Watching feeds independently.
    /// When both feeds return an episode, keep Resume's saved position.
    private func continueWatchingDTOs(
        limit: Int,
        parentID: String?,
        seriesID: String? = nil,
        forHome: Bool = false
    ) async throws -> ContinueWatchingDTOOutcome {
        let dismissals = try forHome ? homeDismissals?.snapshot() ?? .init() : .init()
        let fetchLimit = dismissals.fetchLimit(limit)
        async let resumeTask = client.resumeItems(
            userID: session.userID,
            limit: fetchLimit,
            parentID: parentID
        )
        async let nextUpTask = client.nextUpItems(
            userID: session.userID,
            limit: fetchLimit,
            parentID: parentID,
            seriesID: seriesID
        )

        var resume: [BaseItemDto] = []
        var nextUp: [BaseItemDto] = []
        var successfulEndpointCount = 0
        var firstError: AppError?
        do {
            resume = try await resumeTask
            successfulEndpointCount += 1
        } catch {
            try Task.checkCancellation()
            let appError = Self.appError(from: error)
            if appError == .cancelled { throw appError }
            firstError = appError
            logContinueWatchingFetchFailure(
                endpoint: "/Items/Resume",
                parentID: parentID,
                error: appError
            )
        }
        do {
            nextUp = try await nextUpTask
            successfulEndpointCount += 1
        } catch {
            try Task.checkCancellation()
            let appError = Self.appError(from: error)
            if appError == .cancelled { throw appError }
            firstError = firstError ?? appError
            logContinueWatchingFetchFailure(
                endpoint: "/Shows/NextUp",
                parentID: parentID,
                error: appError
            )
        }

        var seen = Set<String>()
        let candidates = (resume + nextUp).filter { dismissals.admits($0) && seen.insert($0.Id).inserted }
        let merged = try await availableHistory(candidates, refresh: seriesID != nil)
        let scope = parentID == nil ? "account" : seriesID == nil ? "library" : "series"
        PlozzLog.networking.info(
            "\(kind.rawValue) history scope=\(scope) resume=\(resume.count) nextUp=\(nextUp.count) successfulFeeds=\(successfulEndpointCount)/2 items=\(merged.count)"
        )
        return ContinueWatchingDTOOutcome(
            items: merged,
            successfulEndpointCount: successfulEndpointCount,
            firstError: firstError
        )
    }

    private static func appError(from error: Error) -> AppError {
        if let appError = error as? AppError { return appError }
        if error is CancellationError { return .cancelled }
        return .unknown(String(describing: error))
    }

    private func logContinueWatchingFetchFailure(
        endpoint: String,
        parentID: String?,
        error: AppError
    ) {
        let scope = parentID == nil ? "account" : "scoped"
        let diagnostic = LibraryLoadDiagnostic(
            provider: kind, operation: .homeContinueWatching,
            failures: [.init(section: .continueWatching, error: error)]
        )
        LibraryDiagnosticJournal.shared.record(diagnostic)
        PlozzLog.networking.error(
            "History \(endpoint) failed (\(scope)): \(diagnostic.supportText)"
        )
    }

    /// Best-effort map of `seriesID → series last-played date`, used to stamp
    /// NextUp episodes with their series' true recency. Only series referenced by
    /// this feed are fetched, with at most four concurrent requests, so an exhaustive Continue
    /// Watching load never becomes an exhaustive library scan.
    private func seriesLastPlayedDatesBestEffort(
        for items: [BaseItemDto]
    ) async throws -> [String: Date] {
        let seriesIDs = Set(items.compactMap { dto -> String? in
            guard dto.UserData?.LastPlayedDate == nil,
                  dto.Type == "Episode" else { return nil }
            return dto.SeriesId
        }).sorted()
        guard !seriesIDs.isEmpty else { return [:] }

        let series: [BaseItemDto]
        do {
            series = try await client.seriesMetadata(
                userID: session.userID,
                seriesIDs: seriesIDs
            )
        } catch let error as AppError where error == .cancelled {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            try Task.checkCancellation()
            PlozzLog.networking.error(
                "Jellyfin Continue Watching series-recency enrichment failed; preserving feed order: \(String(describing: error))"
            )
            return [:]
        }
        var result: [String: Date] = [:]
        for dto in series {
            guard let date = Self.parseDate(dto.UserData?.LastPlayedDate) else { continue }
            result[dto.Id] = date
        }
        let missing = seriesIDs.filter { result[$0] == nil }
        let dates = try await withThrowingTaskGroup(of: (String, Date?).self) { group in
            try Task.checkCancellation()
            var next = min(4, missing.count)
            for seriesID in missing.prefix(next) {
                group.addTask { try await lastPlayedDate(forSeriesID: seriesID) }
            }
            var dates: [String: Date] = [:]
            for try await (seriesID, date) in group {
                try Task.checkCancellation()
                dates[seriesID] = date
                if next < missing.count {
                    let seriesID = missing[next]
                    next += 1
                    group.addTask { try await lastPlayedDate(forSeriesID: seriesID) }
                }
            }
            return dates
        }
        result.merge(dates) { existing, _ in existing }
        return result
    }

    private func lastPlayedDate(forSeriesID seriesID: String) async throws -> (String, Date?) {
        do {
            let episode = try await client.lastPlayedEpisode(userID: session.userID, seriesID: seriesID)
            return (seriesID, Self.parseDate(episode?.UserData?.LastPlayedDate))
        } catch let error as AppError where error == .cancelled {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            PlozzLog.networking.error(
                "Continue Watching episode-recency lookup failed; keeping undated Next Up: \(String(describing: error))"
            )
            return (seriesID, nil)
        }
    }

    /// Stamps a Continue Watching item that carries no play timestamp of its own —
    /// a next-episode suggestion whose `lastPlayedAt` is nil — with its series'
    /// last-viewed date, so a just-finished show sorts by real recency in a merged
    /// Continue Watching row instead of sinking to the bottom.
    /// In-progress items (already timestamped) and non-episode items are returned
    /// unchanged. The server remains authoritative about NextUp membership; this
    /// timestamp only moves older suggestions farther back.
    private func stampingSeriesRecency(_ item: MediaItem, using seriesDates: [String: Date]) -> MediaItem {
        guard item.lastPlayedAt == nil,
              let seriesID = item.seriesID,
              let date = seriesDates[seriesID] else { return item }
        var copy = item
        copy.lastPlayedAt = date
        return copy
    }

    public func latest(limit: Int) async throws -> [MediaItem] {
        try await mapCards(client.latestItems(userID: session.userID, limit: limit))
    }

    /// The person themselves. In Jellyfin a person *is* an item, so their record
    /// comes back through the ordinary item fetch and its `Overview` is the
    /// biography — no third-party lookup, and no extra client method. A server
    /// that has no record for the id simply throws, which surfaces as "no
    /// biography" rather than as a failed page.
    public func person(id: String) async throws -> MediaPerson? {
        guard let dto = try? await client.presentationItem(userID: session.userID, id: id) else { return nil }
        guard let name = dto.Name, !name.isEmpty else { return nil }
        let overview = dto.Overview.flatMap { $0.isEmpty ? nil : $0 }
        return MediaPerson(
            id: id,
            name: name,
            imageURL: client.imageURL(itemID: id, kind: .primary, maxWidth: 400, tag: nil),
            biography: overview
        )
    }

    /// The same two lookups by name, used when this server is *not* the one the
    /// person came from and therefore has never seen their id.
    public func items(withPersonNamed name: String, limit: Int) async throws -> [MediaItem] {
        guard !name.isEmpty else { return [] }
        return try await mapCards(client.itemsWithPersonNamed(
            userID: session.userID,
            name: name,
            limit: limit
        ))
    }

    public func person(named name: String) async throws -> MediaPerson? {
        guard !name.isEmpty else { return nil }
        guard let dto = try? await client.personNamed(name) else { return nil }
        guard let resolved = dto.Name, !resolved.isEmpty else { return nil }
        let overview = dto.Overview.flatMap { $0.isEmpty ? nil : $0 }
        return MediaPerson(
            id: dto.Id,
            name: resolved,
            imageURL: client.imageURL(itemID: dto.Id, kind: .primary, maxWidth: 400, tag: nil),
            biography: overview
        )
    }

    /// Titles in this library featuring a person. The id is Jellyfin's own person
    /// GUID — the same one `map(people:)` puts on `MediaPerson` — so no external
    /// identity lookup is involved and the results are always playable.
    public func items(withPerson personID: String, limit: Int) async throws -> [MediaItem] {
        try await mapCards(client.itemsWithPerson(
            userID: session.userID,
            personID: personID,
            limit: limit
        ))
    }

    /// Library-scoped Continue Watching. Jellyfin's Resume/NextUp feeds don't
    /// report each item's owning library (an episode's `ParentId` is its season),
    /// so the only reliable way to attribute — and therefore Home-filter — items
    /// is to fetch them **scoped to each visible library** via `ParentId` and
    /// stamp the result. `nil` keeps the fast unscoped feed (used when the user
    /// has hidden nothing on this account). An empty scope never fetches history.
    public func continueWatching(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        try await historyItems(limit: limit, inLibraries: libraryIDs, forHome: false)
    }

    private func historyItems(limit: Int, inLibraries libraryIDs: [String]?, forHome: Bool) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        guard let libraryIDs = libraryIDs?.filter({ $0 != collectionDirectoryID }) else {
            return try await historyItems(limit: limit, includeSeriesRecency: true, forHome: forHome)
        }
        guard !libraryIDs.isEmpty else { return [] }

        // Cap concurrent per-library requests: a user with many libraries would
        // otherwise fire 2×libraries requests (resume + next-up) in one burst,
        // flooding the shared URLSession pool and the server. 4 in flight keeps
        // Home load fast without swamping either.
        let limiter = ConcurrencyLimiter(limit: 4)
        let perLibrary: [ContinueWatchingDTOOutcome] = try await withThrowingTaskGroup(
            of: (Int, ContinueWatchingDTOOutcome).self
        ) { group in
            for (index, libraryID) in libraryIDs.enumerated() {
                group.addTask {
                    try await limiter.run {
                        let outcome = try await continueWatchingDTOs(
                            limit: limit,
                            parentID: libraryID, forHome: forHome
                        )
                        return (index, outcome)
                    }
                }
            }
            var byIndex: [Int: ContinueWatchingDTOOutcome] = [:]
            for try await (index, outcome) in group {
                byIndex[index] = outcome
            }
            return libraryIDs.indices.compactMap { byIndex[$0] }
        }

        let successfulEndpointCount = perLibrary.reduce(0) {
            $0 + $1.successfulEndpointCount
        }
        let firstError = perLibrary.compactMap(\.firstError).first
        guard successfulEndpointCount > 0,
              perLibrary.contains(where: { !$0.items.isEmpty }) || firstError == nil else {
            throw firstError ?? AppError.invalidResponse
        }

        // Series play dates are user-global (not library-scoped), so fetch once and
        // stamp every library's NextUp suggestions with their series' true recency.
        let seriesDates = try await seriesLastPlayedDatesBestEffort(
            for: perLibrary.flatMap(\.items)
        )
        var seen = Set<String>()
        var result: [MediaItem] = []
        for (libraryID, outcome) in zip(libraryIDs, perLibrary) {
            for dto in outcome.items {
                let item = stampingSeriesRecency(historyItem(dto), using: seriesDates)
                guard !forHome || ContinueWatchingPolicy.admits(item), seen.insert(dto.Id).inserted else { continue }
                result.append(item.taggingLibrary(libraryID))
            }
        }
        logContinueWatchingFeed(
            perLibrary.flatMap(\.items),
            endpoint: "Items/Resume + Shows/NextUp (scoped to \(libraryIDs.count) libraries)"
        )
        // Order by effective recency, then cap once — same rationale as the unscoped
        // path: a just-finished show's stamped next episode must survive the cut.
        let ordered = orderedByEffectiveRecency(result)
        return limit == Int.max ? ordered : Array(ordered.prefix(limit))
    }

    /// Library-scoped Recently Added — see ``continueWatching(limit:inLibraries:)``
    /// for why Jellyfin must scope the fetch to attribute each item's library.
    public func latest(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        guard let libraryIDs = libraryIDs?.filter({ $0 != collectionDirectoryID }) else {
            return try await latest(limit: limit)
        }
        guard !libraryIDs.isEmpty else { return [] }

        let userID = session.userID
        let client = self.client
        // Bound concurrent per-library fetches (see continueWatching above).
        let limiter = ConcurrencyLimiter(limit: 4)
        let perLibrary: [[BaseItemDto]] = await withTaskGroup(of: (Int, [BaseItemDto]).self) { group in
            for (index, libraryID) in libraryIDs.enumerated() {
                group.addTask {
                    await limiter.run {
                        let items = (try? await client.latestItems(userID: userID, limit: limit, parentID: libraryID)) ?? []
                        return (index, items)
                    }
                }
            }
            var byIndex: [Int: [BaseItemDto]] = [:]
            for await (index, items) in group { byIndex[index] = items }
            return libraryIDs.indices.compactMap { byIndex[$0] }
        }

        var seen = Set<String>()
        let selected = zip(libraryIDs, perLibrary).flatMap { libraryID, dtos in
            dtos.filter { seen.insert($0.Id).inserted }.map { (libraryID, $0) }
        }.prefix(limit)
        let cards = try await mapCards(selected.map(\.1))
        return zip(selected, cards).map { $1.taggingLibrary($0.0) }
    }

    public func libraryItems(ids: [String]) async throws -> [MediaItem] {
        let items = try await client.libraryItems(userID: session.userID, ids: ids)
        try Task.checkCancellation()
        return try await mapCards(items)
    }

    public func item(id: String) async throws -> MediaItem {
        let dto = try await HTTPResponseDiagnostics.$route.withValue(.itemDetail) {
            try await client.presentationItem(userID: session.userID, id: id)
        }
        if kind == .emby { await probeDescriptors.remember(itemID: id, sources: dto.MediaSources) }
        var item = try await mapCards([dto])[0]
        if let preview = try await catalogPreviews([dto], refresh: true)[dto.Id] {
            item.locallyValidatedPlayableSource = false
            item.scheduledAirDate = preview.airDate
            item.scheduledAirDateHasTime = preview.datePrecision == .dateAndTime
            return item
        }
        if let revision = filePresentationRevision(dto) {
            item.filePresentationEvidence = .catalog(revision)
            if let facts = await filePresentations.facts(for: revision) {
                item.versions = facts.versions
                item.mediaInfo = facts.mediaInfo
                item.filePresentationEvidence = .resolved(revision)
                try Task.checkCancellation()
                return projectingWatchHistory(item)
            }
        }
        if kind == .jellyfin, item.kind == .movie, dto.Path?.lowercased().hasSuffix(".strm") == true {
            item.filePresentationEvidence = .streamPointer(filePresentationRevision(dto))
        } else if kind == .jellyfin, dto.isIndexedSingleVideoFile {
            do {
                let streams = try await client.primaryFileStreams(userID: session.userID, item: dto)
                if !streams.isEmpty {
                    item.mediaInfo = Self.sourceMetadata(container: dto.Container, streams: streams,
                                                         fileName: dto.Path.flatMap(Self.fileName(fromPath:)))
                }
            } catch let error as AppError where !error.deniesLibraryAccess && !error.interruptsAccountReads
                && error != .notFound && error != .invalidResponse {
                PlozzLog.networking.debug("Primary file badges unavailable; retaining catalog metadata.")
            }
        }
        try Task.checkCancellation()
        return projectingWatchHistory(item)
    }

    private func filePresentationRevision(_ dto: BaseItemDto) -> String? {
        guard kind == .jellyfin, let etag = dto.Etag, !etag.isEmpty else { return nil }
        return [accountID, credentialRevision.rawValue.uuidString, session.server.id, session.userID, dto.Id, dto.Type ?? "", etag]
            .map { "\($0.utf8.count):\($0)" }.joined()
    }

    public func downloadVersionItem(id: String) async throws -> MediaItem {
        if kind == .emby { return try await item(id: id) }
        guard let item = try await downloadVersionItems(ids: [id]).first else { throw AppError.notFound }
        return item
    }

    public func downloadVersionItems(ids: [String]) async throws -> [MediaItem] {
        try await client.downloadItems(userID: session.userID, ids: ids).map(map(item:))
    }

    public func serverRatings(for item: MediaItem) async throws -> [ExternalRating]? {
        try await serverRatingsReader.ratings(for: item, client: client)
    }

    public func cachedServerRatings(for item: MediaItem) async -> [ExternalRating]? {
        await serverRatingsReader.cachedRatings(for: item)
    }

    public func playbackItem(id: String) async throws -> MediaItem {
        // The inventory below supplies file facts. Asking for an all-fields
        // Jellyfin DTO here would resolve the same STRM a second time.
        let dto = try await HTTPResponseDiagnostics.$route.withValue(.itemDetail) {
            try await client.presentationItem(userID: session.userID, id: id, forPlayback: true)
        }
        guard dto.Id == id else { throw AppError.invalidResponse }
        var item = map(item: dto)
        if item.kind == .movie || item.kind == .episode {
            // Version -> Play may repeat the same discovery. Recheck the viewer's
            // catalog record and allow one handoff, never a sliding cache hit.
            if kind == .jellyfin, let previous = await filePresentations.take(id),
               previous.canReuseInventory, !previous.facts.versions.isEmpty,
               let revision = filePresentationRevision(dto), revision == filePresentationRevision(previous.detail),
               dto.Type == previous.detail.Type {
                try Task.checkCancellation()
                item.versions = previous.facts.versions
                item.mediaInfo = previous.facts.mediaInfo
                item.filePresentationEvidence = .resolved(revision)
                await filePresentations.stage(dto, facts: previous.facts, previous: previous)
                return projectingWatchHistory(item)
            }
            if kind == .jellyfin {
                let revision = filePresentationRevision(dto)
                let facts: JellyfinFilePresentations.Facts
                if let revision, let shared = try await inventoryFacts(id: id, revision: revision, preparing: false) {
                    facts = shared
                } else {
                    let sources = try await playbackSources(id: id, revision: revision)
                    facts = try Self.fileFacts(id: id, sources: sources)
                }
                try Task.checkCancellation()
                item.versions = facts.versions
                item.mediaInfo = facts.mediaInfo
                await filePresentations.stage(dto, facts: facts)
                if let revision {
                    item.filePresentationEvidence = .resolved(revision)
                    await filePresentations.remember(revision, facts: facts)
                }
            } else {
                let sources = try await playbackSources(id: id, revision: nil)
                item.versions = Self.versions(from: sources)
            }
        }
        return projectingWatchHistory(item)
    }

    /// Share the mapping step as well as the GET: large lists can still be
    /// processing when Play arrives. A skipped idle-only read is not a Play failure.
    private func inventoryFacts(
        id: String, revision: String, preparing: Bool
    ) async throws -> JellyfinFilePresentations.Facts? {
        try await inventoryReads.run(key: revision) {
            if preparing, await filePresentations.hasHandoff(id) { return nil }
            if let facts = await filePresentations.preparedFacts(for: revision) { return facts }
            let sources: [MediaSourceInfo]
            do {
                sources = try await playbackSources(id: id, revision: revision, onlyIfIdle: preparing)
            } catch is PlaybackInfoRequestCoordinator.ServerBusy {
                return nil
            } catch AppError.rateLimited where preparing {
                // An explicit reader joining a warm GET still owns its usual
                // Retry-After policy. The preparer itself must not retry.
                return nil
            }
            try Task.checkCancellation()
            let facts = try Self.fileFacts(id: id, sources: sources)
            if preparing { await filePresentations.prepare(facts, revision: revision) }
            return facts
        }
    }

    private static func fileFacts(id: String, sources: [MediaSourceInfo]) throws -> JellyfinFilePresentations.Facts {
        guard let first = sources.first, let defaultSourceID = first.Id else { throw AppError.invalidResponse }
        let metadata = sourceMetadata(
            container: first.Container, streams: first.MediaStreams ?? [],
            sourceRevision: sourceRevision(itemID: id, source: first),
            fileSizeBytes: fileSizeBytes(for: first), fileName: first.Path.flatMap(fileName(fromPath:)),
            declaredAudioLanguages: declaredAudioLanguages(for: first)
        )
        var versions = versions(from: sources)
        // Lazy inventories can mix inspected tracks with estimates derived
        // from file size and title runtime. Keep every choice and its label.
        let measuredHeights = Set(versions.compactMap { version -> Int? in
            guard let info = version.sourceMetadata, (info.video?.frameRate ?? 0) > 0,
                  (info.audio?.sampleRate ?? 0) > 0 else { return nil }
            return version.height
        })
        for index in versions.indices {
            guard let height = versions[index].height, measuredHeights.contains(height),
                  let info = versions[index].sourceMetadata, info.video?.frameRate == nil,
                  info.audio?.sampleRate == nil, info.video?.bitrate == nil,
                  versions[index].bitrate != nil else { continue }
            versions[index].hasProvisionalBitrate = true
        }
        let files = Dictionary(sources.compactMap { source in
            source.Id.map { ($0, JellyfinFilePresentations.Facts.File(container: source.Container, tag: source.ETag)) }
        }, uniquingKeysWith: { first, _ in first })
        return .init(defaultSourceID: defaultSourceID, versions: versions, mediaInfo: metadata, files: files)
    }

    private func playbackSources(id: String, revision: String?, onlyIfIdle: Bool = false) async throws -> [MediaSourceInfo] {
        let inventory = try await client.playbackSourceInventory(
            userID: session.userID, itemID: id, revision: revision, onlyIfIdle: onlyIfIdle
        )
        try Task.checkCancellation()
        try validateStreamingDecision(inventory, route: .playbackInventory)
        let ids = inventory.MediaSources.compactMap(\.Id)
        guard !ids.isEmpty, ids.count == inventory.MediaSources.count,
              ids.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              Set(ids).count == ids.count else {
            let reason: ResponseValidationDiagnostic.Reason
            if inventory.MediaSources.isEmpty { reason = .emptySources }
            else if ids.count != inventory.MediaSources.count { reason = .missingSourceID }
            else if ids.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                reason = .blankSourceID
            } else { reason = .duplicateSourceID }
            HTTPResponseDiagnostics.recordValidationFailure(
                reason, route: .playbackInventory, sourceCount: inventory.MediaSources.count
            )
            throw AppError.invalidResponse
        }
        // Placeholder item streams must not overwrite the real first
        // source's language, codec, or quality facts.
        let sources = inventory.MediaSources.filter { !Self.isUnavailablePlaceholder($0, itemID: id) }
        guard !sources.isEmpty else {
            if !onlyIfIdle, let revision { await filePresentations.remove(revision) }
            HTTPResponseDiagnostics.recordValidationFailure(
                .unavailablePlaceholder, route: .playbackInventory, sourceCount: inventory.MediaSources.count
            )
            PlozzLog.playback.error("The server returned an unavailable-source placeholder.")
            throw StreamingQualityError.noStreams
        }
        await probeDescriptors.remember(itemID: id, sources: sources)
        return sources
    }

    public func trailers(for itemID: String) async throws -> [MediaItem] {
        // Jellyfin's legacy extras routes ignore Fields. Use the catalog counts
        // to avoid those routes for empty lists; absent counts are not zero.
        let metadata = kind == .jellyfin ? try await client.extraMetadata(userID: session.userID, id: itemID) : nil
        try Task.checkCancellation()
        HandoffDiagnostics.emit("trailer CATALOG item=\(HandoffDiagnostics.correlationID(itemID)) localCount=\(metadata?.LocalTrailerCount ?? -1)")
        async let localTask = metadata?.canSkipLocalTrailers == true ? [] : client.localTrailers(userID: session.userID, id: itemID)
        async let remoteTask = kind == .jellyfin ? metadata?.RemoteTrailers ?? [] : client.embyRemoteTrailers(userID: session.userID, id: itemID)

        // Local trailer files play through the normal provider path; server
        // remote trailers are links that open in YouTube. Both are best-effort
        // so one failing doesn't hide the
        // other.
        let local: [MediaItem]
        do {
            local = try await localTask.map { map(item: $0).markingAsTrailer() }
        } catch {
            let reason = (error as? AppError).map(HandoffDiagnostics.errorCode) ?? String((error as NSError).code)
            HandoffDiagnostics.emit("trailer LOCAL_FAILED item=\(HandoffDiagnostics.correlationID(itemID)) error=\(reason)")
            local = []
        }
        let remote = ((try? await remoteTask) ?? []).compactMap { link -> MediaItem? in
            guard let url = link.Url else { return nil }
            return MediaItem.youTubeTrailer(fromURL: url, title: link.Name ?? "Trailer")
        }
        try Task.checkCancellation()
        return local + remote
    }

    public func extras(for itemID: String) async throws -> [MediaExtra] {
        @Sendable func capture(
            _ operation: @escaping @Sendable () async throws -> [BaseItemDto]
        ) async -> Result<[BaseItemDto], AppError> {
            do {
                return .success(try await operation())
            } catch let error as AppError {
                return .failure(error)
            } catch is CancellationError {
                return .failure(.cancelled)
            } catch {
                return .failure(.unknown(String(describing: error)))
            }
        }

        let metadata = kind == .jellyfin ? try await client.extraMetadata(userID: session.userID, id: itemID) : nil
        try Task.checkCancellation()
        async let trailersResult = capture {
            if metadata?.canSkipLocalTrailers == true { return [] }
            return try await client.localTrailers(userID: session.userID, id: itemID)
        }
        async let featuresResult = capture {
            if metadata?.SpecialFeatureCount == 0 { return [] }
            return try await client.specialFeatures(userID: session.userID, id: itemID)
        }
        let (resolvedTrailers, resolvedFeatures) = await (trailersResult, featuresResult)
        try Task.checkCancellation()
        if case let .failure(trailersError) = resolvedTrailers,
           case .failure = resolvedFeatures {
            throw trailersError
        }
        let trailers = (try? resolvedTrailers.get()) ?? []
        let features = (try? resolvedFeatures.get()) ?? []
        let localTrailers = trailers.map { dto in
            MediaExtra(
                item: map(item: dto),
                kind: .trailer,
                rawProviderType: dto.ExtraType ?? "Trailer",
                supportsResume: dto.SupportsResume ?? true
            )
        }
        let specialFeatures = features
            .filter { dto in
                dto.`Type`?.caseInsensitiveCompare("Audio") != .orderedSame
                    && dto.MediaType?.caseInsensitiveCompare("Audio") != .orderedSame
            }
            .map { dto in
            let rawType = dto.ExtraType ?? dto.`Type`
            let extraKind = MediaExtraKind(rawProviderValue: rawType)
            return MediaExtra(
                item: map(item: dto),
                kind: extraKind,
                rawProviderType: rawType,
                supportsResume: dto.SupportsResume ?? true
            )
        }
        return MediaExtra.ordered(localTrailers + specialFeatures)
    }

    public func themeMusic(for itemID: String) async throws -> ThemeMusic? {
        if let song = try? await client.themeSongs(userID: session.userID, id: itemID).Items.first,
           !song.Id.isEmpty {
            let playSessionID = UUID().uuidString
            let locator = try AuthenticatedHTTPPlaybackLocator(
                provider: kind,
                accountID: accountID,
                credentialRevision: credentialRevision,
                itemID: song.Id,
                deliveryMode: .serverTranscode,
                formatHint: MediaFormatHint(container: "ts"),
                purpose: .themeMusic,
                resource: try client.audioStreamResource(itemID: song.Id, profile: .theme),
                playSessionID: playSessionID
            )
            return ThemeMusic(
                itemID: itemID,
                playbackSource: .authenticatedHTTP(locator),
                title: song.Name
            )
        }

        let item = try? await client.presentationItem(userID: session.userID, id: itemID)
        let tvdbID = item?.ProviderIds?["Tvdb"] ?? item?.ProviderIds?["tvdb"]
        guard let archiveURL = await themeArchiveResolver(tvdbID) else { return nil }
        return ThemeMusic(
            itemID: itemID,
            playbackSource: .publicURL(
                try SecretFreeURLSource(url: archiveURL)
            ),
            title: item?.Name
        )
    }

    public func children(of itemID: String) async throws -> [MediaItem] {
        try await episodeListing(containerID: itemID, seriesID: nil).items
    }

    public func episodes(inSeason seasonID: String, ofSeries seriesID: String) async throws -> [MediaItem] {
        try await episodeListing(containerID: seasonID, seriesID: seriesID).items
    }

    public func episodeListing(containerID: String, seriesID: String?) async throws -> EpisodeChildListing {
        let response: [BaseItemDto]
        let origin: EpisodeRailDiagnostic.List.Origin
        if kind == .jellyfin, let seriesID {
            response = try await client.episodes(userID: session.userID, seriesID: seriesID, seasonID: containerID)
            origin = .seasonRequest
        } else {
            response = try await client.children(userID: session.userID, parentID: containerID)
            origin = .childrenRequest
        }
        let upcoming = try await catalogPreviews(response, refresh: seriesID != nil)
        var returnedEpisodes = 0
        let children = try await mapCards(response).compactMap { child -> MediaItem? in
            if child.kind == .episode { returnedEpisodes += 1 }
            return child.isMetadataOnlyEpisode || upcoming[child.id] != nil ? nil : child
        }
        return EpisodeChildListing(
            items: origin == .seasonRequest ? children : Self.canonicalChildOrder(children),
            upcoming: response.compactMap { upcoming[$0.Id] },
            evidence: .init(origin: origin, returnedEpisodes: returnedEpisodes)
        )
    }

    /// A generated file path and PlayAccess=Full describe the catalog, not a resolved copy.
    /// Some catalogs date an episode a day early. Check the exact series/season/episode
    /// against the schedule on the release boundary, never by title or episode IMDb ID.
    private func catalogPreviews(_ records: [BaseItemDto], refresh: Bool) async throws -> [String: UpcomingEpisode] {
        guard kind == .jellyfin else { return [:] }
        var result: [String: UpcomingEpisode] = [:]
        var schedules: [String: [UpcomingEpisode]] = [:]
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        // Yesterday's catalog date can still mean a timed premiere later today.
        let boundary = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        for dto in records {
            guard dto.Type == "Episode", let remux = dto.Remux, remux.HasVerifiedSource != true,
                  let seriesID = dto.SeriesId, let season = dto.ParentIndexNumber, let number = dto.IndexNumber,
                  let day = dto.catalogReleaseDay, day >= boundary else { continue }
            if day > now {
                result[dto.Id] = UpcomingEpisode(
                    seriesIdentity: .sameItemID(seriesID), seasonNumber: season, episodeNumber: number,
                    title: dto.Name, airDate: day, datePrecision: .dateOnly, source: .server, refreshedAt: now
                )
            }
            guard let catalogSchedule, let key = remux.StremioId else { continue }
            let parts = key.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 3, Int(parts[1]) == season, Int(parts[2]) == number,
                  parts[0].hasPrefix("tt"), parts[0].count > 2,
                  parts[0].dropFirst(2).allSatisfy({ $0.isASCII && $0.isNumber }) else { continue }
            let imdb = String(parts[0])
            if schedules[imdb] == nil {
                let series = MediaItem(id: seriesID, title: dto.SeriesName ?? "", kind: .series, providerIDs: ["Imdb": imdb])
                schedules[imdb] = await catalogSchedule(series, refresh)
                try Task.checkCancellation()
            }
            if let match = schedules[imdb]?.first(where: { $0.seasonNumber == season && $0.episodeNumber == number && $0.airDate > now }) {
                result[dto.Id] = match
            }
        }
        return result
    }

    /// Emby and Jellyfin can apply `SortName` differently (e.g. Episode 10 before
    /// Episode 2). Numbered seasons/episodes are always displayed in broadcast
    /// order; unnumbered extras retain their original server order at the end.
    static func canonicalChildOrder(_ children: [MediaItem]) -> [MediaItem] {
        children.enumerated().sorted { lhs, rhs in
            let left = hierarchyOrdinal(lhs.element)
            let right = hierarchyOrdinal(rhs.element)
            switch (left, right) {
            case let (.some(left), .some(right)) where left != right:
                return left < right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    private static func hierarchyOrdinal(_ item: MediaItem) -> (Int, Int)? {
        switch item.kind {
        case .season:
            guard let season = item.seasonNumber else { return nil }
            return (season, -1)
        case .episode:
            guard let episode = item.episodeNumber else { return nil }
            return (item.seasonNumber ?? 0, episode)
        default:
            return nil
        }
    }

    public func mediaSegments(for itemID: String) async throws -> [MediaSegment] {
        if kind == .emby {
            let item = try? await client.item(userID: session.userID, id: itemID)
            return Self.map(
                embyChapters: item?.Chapters ?? [],
                runtimeTicks: item?.RunTimeTicks
            )
        }
        // Best-effort: servers without a media-segment provider 404 here, which
        // should degrade to "no skip markers" rather than failing playback.
        let dtos = (try? await client.mediaSegments(itemID: itemID)) ?? []
        return dtos.compactMap(Self.map(segment:))
    }

    /// Emby stores intro/credit markers in `Chapters` rather than Jellyfin's
    /// `/MediaSegments` endpoint. Pair intro markers and extend credits to runtime.
    private static func map(
        embyChapters chapters: [ChapterInfoDto],
        runtimeTicks: Int64?
    ) -> [MediaSegment] {
        let sorted = chapters.sorted {
            ($0.StartPositionTicks ?? 0) < ($1.StartPositionTicks ?? 0)
        }
        var introStart: Int64?
        var result: [MediaSegment] = []
        for chapter in sorted {
            guard let ticks = chapter.StartPositionTicks else { continue }
            switch chapter.MarkerType?.lowercased() {
            case "introstart":
                introStart = ticks
            case "introend":
                if let start = introStart, ticks > start {
                    result.append(MediaSegment(
                        kind: .intro,
                        start: JellyfinTicks.seconds(fromTicks: start) ?? 0,
                        end: JellyfinTicks.seconds(fromTicks: ticks) ?? 0
                    ))
                }
                introStart = nil
            case "creditsstart":
                if let runtimeTicks, runtimeTicks > ticks {
                    result.append(MediaSegment(
                        kind: .credits,
                        start: JellyfinTicks.seconds(fromTicks: ticks) ?? 0,
                        end: JellyfinTicks.seconds(fromTicks: runtimeTicks) ?? 0
                    ))
                }
            default:
                continue
            }
        }
        return result
    }

    /// Maps a Jellyfin media-segment DTO onto the provider-agnostic
    /// `MediaSegment`. Jellyfin calls the closing-credits segment `Outro`; Plozz
    /// normalises that to `.credits`. Ticks are 100-nanosecond units.
    private static func map(segment dto: MediaSegmentDto) -> MediaSegment? {
        guard let startTicks = dto.StartTicks, let endTicks = dto.EndTicks, endTicks > startTicks else {
            return nil
        }
        let kind: MediaSegment.Kind
        switch dto.segmentType?.lowercased() {
        case "intro": kind = .intro
        case "outro", "credits": kind = .credits
        case "recap": kind = .recap
        case "preview": kind = .preview
        case "commercial": kind = .commercial
        default: kind = .unknown
        }
        let ticksPerSecond = 10_000_000.0
        return MediaSegment(
            id: dto.Id ?? "\(dto.segmentType ?? "segment")-\(startTicks)",
            kind: kind,
            start: Double(startTicks) / ticksPerSecond,
            end: Double(endTicks) / ticksPerSecond
        )
    }

    public func tagCandidates(_ tag: String, in libraryID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        // A literal list separator must not turn one tag into a multi-tag query.
        let singleTag = tag.contains("|") || tag.contains(",") ? nil : tag
        let response = try await client.items(
            userID: session.userID, parentID: libraryID, includeItemTypes: Self.query(forContainerKind: kind).includeItemTypes,
            recursive: true, startIndex: page.startIndex, limit: page.limit, sort: page.sort,
            fields: "PrimaryImageAspectRatio,ProviderIds,Genres,Tags", tag: singleTag
        )
        guard let total = response.TotalRecordCount else { throw AppError.invalidResponse }
        return MediaPage(items: try await mapCards(response.Items), startIndex: page.startIndex, totalCount: total)
    }

    public func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        if page.sort.field == .lastEpisodeDateAdded && kind != .series { throw AppError.invalidResponse }
        if containerID == collectionDirectoryID {
            guard kind == .collection, page.filters.isEmpty else { throw AppError.invalidResponse }
            return try await collections(in: containerID, page: page)
        }
        if let projected = try await projectedLibraryPage(in: containerID, kind: kind, page: page) { return projected }
        let (recursive, includeItemTypes) = Self.query(forContainerKind: kind)
        PlozzLog.networking.info(
            "Library browse: container=\(containerID) kind=\(kind.rawValue) recursive=\(recursive) types=\(includeItemTypes.joined(separator: ",")) start=\(page.startIndex) limit=\(page.limit) sort=\(page.sort.field.rawValue)/\(page.sort.direction.rawValue)"
        )
        do {
            let response = try await client.items(
                userID: session.userID,
                parentID: containerID,
                includeItemTypes: includeItemTypes,
                recursive: recursive,
                startIndex: page.startIndex,
                limit: page.limit,
                sort: page.sort,
                filters: page.filters,
                useServerCollections: page.usesServerCollections(for: kind)
            )
            let items = try await mapCards(response.Items)
            PlozzLog.networking.info(
                "Library browse: container=\(containerID) returned=\(items.count) total=\(response.TotalRecordCount ?? -1)"
            )
            return MediaPage(
                items: items,
                startIndex: page.startIndex,
                totalCount: response.TotalRecordCount ?? (page.startIndex + items.count)
            )
        } catch {
            PlozzLog.networking.error("Library browse failed: container=\(containerID) error=\(String(describing: error))")
            throw error
        }
    }

    public func collectionMembers(of collectionID: String, page: PageRequest) async throws -> MediaPage {
        guard page.startIndex >= 0, page.limit > 0 else { throw AppError.invalidResponse }
        let response = try await client.collectionMembers(
            userID: session.userID, collectionID: collectionID, page: page
        )
        let count = response.Items.count
        return MediaPage(
            items: try await mapCards(response.Items),
            startIndex: page.startIndex,
            totalCount: response.TotalRecordCount
                ?? (page.startIndex + count + (count == page.limit && count > 0 ? 1 : 0))
        )
    }

    public func videoPlaylists(in libraryID: String, page: PageRequest) async throws -> MediaPage {
        guard !libraryID.isEmpty, page.startIndex >= 0, page.limit > 0 else {
            throw AppError.invalidResponse
        }
        let key = "\(libraryID)#\(page.sort.direction.rawValue)"
        let snapshot = try await videoPlaylistCache.snapshot(
            key: key, refresh: page.startIndex == 0
        ) {
            let batchSize = 200
            var candidates: [BaseItemDto] = []
            var start = 0
            var seenCandidates = Set<String>()
            repeat {
                try Task.checkCancellation()
                let response = try await self.client.videoPlaylistCandidates(
                    userID: self.session.userID, start: start, limit: batchSize
                )
                guard response.Items.allSatisfy({ $0.Type == "Playlist" }),
                      response.Items.allSatisfy({ !$0.Id.isEmpty && seenCandidates.insert($0.Id).inserted }),
                      !response.Items.isEmpty
                        || response.TotalRecordCount.map({ start >= $0 }) != false
                else { throw AppError.invalidResponse }
                candidates += response.Items.filter { $0.MediaType?.caseInsensitiveCompare("Audio") != .orderedSame }
                start += response.Items.count
                if response.Items.isEmpty || response.TotalRecordCount.map({ start >= $0 }) == true {
                    break
                }
            } while true
            guard !candidates.isEmpty else { return [] }

            var libraryIDs = Set<String>()
            start = 0
            repeat {
                try Task.checkCancellation()
                let response = try await self.client.collectionScopeItems(
                    userID: self.session.userID, parentID: libraryID,
                    recursive: true, start: start, limit: batchSize
                )
                guard response.Items.allSatisfy({ !$0.Id.isEmpty && libraryIDs.insert($0.Id).inserted }),
                      !response.Items.isEmpty
                        || response.TotalRecordCount.map({ start >= $0 }) != false
                else { throw AppError.invalidResponse }
                start += response.Items.count
                if response.Items.isEmpty || response.TotalRecordCount.map({ start >= $0 }) == true {
                    break
                }
            } while true
            guard !libraryIDs.isEmpty else { return [] }

            let client = self.client
            let userID = self.session.userID
            let memberIDs = libraryIDs
            let matches = try await withThrowingTaskGroup(of: (Int, Bool).self) { group in
                var nextIndex = min(4, candidates.count)
                for index in 0..<nextIndex {
                    let id = candidates[index].Id
                    group.addTask {
                        (index, try await Self.playlist(
                            id: id, containsAny: memberIDs, client: client, userID: userID
                        ))
                    }
                }
                var found = Set<Int>()
                for try await (index, matching) in group {
                    if matching { found.insert(index) }
                    if nextIndex < candidates.count {
                        let index = nextIndex
                        let id = candidates[index].Id
                        nextIndex += 1
                        group.addTask {
                            (index, try await Self.playlist(
                                id: id, containsAny: memberIDs, client: client, userID: userID
                            ))
                        }
                    }
                }
                return found
            }
            let scoped = candidates.enumerated().compactMap { index, dto in
                matches.contains(index) ? self.map(item: dto).taggingLibrary(libraryID) : nil
            }
            return scoped.sorted {
                let comparison = $0.title.localizedStandardCompare($1.title)
                return page.sort.direction == .ascending
                    ? comparison == .orderedAscending : comparison == .orderedDescending
            }
        }
        return MediaPage(
            items: Array(snapshot.dropFirst(page.startIndex).prefix(page.limit)),
            startIndex: page.startIndex, totalCount: snapshot.count
        )
    }

    private static func playlist(
        id: String, containsAny libraryIDs: Set<String>, client: JellyfinClient, userID: String
    ) async throws -> Bool {
        guard !id.isEmpty else { throw AppError.invalidResponse }
        var start = 0
        var previousIDs: [String]?
        while true {
            try Task.checkCancellation()
            let response = try await client.playlistItems(
                userID: userID, playlistID: id, start: start, limit: 100
            )
            if response.Items.contains(where: { libraryIDs.contains($0.Id) }) { return true }
            let ids = response.Items.map(\.Id)
            guard ids.allSatisfy({ !$0.isEmpty }),
                  (response.TotalRecordCount != nil || ids != previousIDs),
                  !response.Items.isEmpty || response.TotalRecordCount.map({ start >= $0 }) != false
            else { throw AppError.invalidResponse }
            previousIDs = ids
            start += response.Items.count
            if response.Items.isEmpty || response.TotalRecordCount.map({ start >= $0 }) == true { return false }
        }
    }

    public func videoPlaylistMembers(of playlistID: String, page: PageRequest) async throws -> MediaPage {
        guard !playlistID.isEmpty, page.startIndex >= 0, page.limit > 0 else {
            throw AppError.invalidResponse
        }
        let response = try await client.playlistItems(
            userID: session.userID, playlistID: playlistID,
            start: page.startIndex, limit: page.limit
        )
        return MediaPage(
            items: try await mapCards(response.Items),
            startIndex: page.startIndex,
            totalCount: response.TotalRecordCount
                ?? (page.startIndex + response.Items.count
                    + (response.Items.count == page.limit && !response.Items.isEmpty ? 1 : 0))
        )
    }

    /// The alphabet fast-scroll index for a name-sorted library. For each of
    /// A…Z it asks the server how many items sort before that letter
    /// (`NameLessThan=L`, matched against `SortName` — the same key the browse
    /// sorts by), which is exactly that letter's grid offset. The `"#"` bucket
    /// (digits/symbols) is the count before "A". Non-name sorts have no letter
    /// to jump to, so return empty and the rail stays hidden.
    ///
    /// The total first verifies count-only support, then two disjoint Z queries
    /// detect ignored alphabet filters. Supported A…Y counts fan out concurrently
    /// (bounded), once per browse session/sort.
    public func letterIndex(
        in containerID: String,
        kind: MediaItemKind,
        sort: CoreModels.SortDescriptor
    ) async throws -> [LibraryLetterIndexEntry] {
        try await filteredLetterIndex(in: containerID, kind: kind, sort: sort, filters: .all)
    }

    func filteredLetterIndex(
        in containerID: String, kind: MediaItemKind,
        sort: CoreModels.SortDescriptor, filters: LibraryFilters
    ) async throws -> [LibraryLetterIndexEntry] {
        guard sort.field == .name, containerID != collectionDirectoryID else { return [] }
        let (recursive, includeItemTypes) = Self.query(forContainerKind: kind)
        let letters = LibraryLetterIndex.railLetters.filter { $0 != "#" }
        let userID = session.userID
        let client = client
        guard let total = try await client.itemCount(
            userID: userID, parentID: containerID,
            includeItemTypes: includeItemTypes, recursive: recursive, filters: filters
        ) else {
            PlozzLog.networking.info(
                "Library alphabet index unavailable: server returned items for a count-only request"
            )
            return []
        }
        async let beforeLastLetterTask = client.itemCount(
            userID: userID, parentID: containerID,
            includeItemTypes: includeItemTypes, recursive: recursive,
            nameLessThan: "Z", filters: filters
        )
        async let lastLetterTask = client.itemCount(
            userID: userID, parentID: containerID,
            includeItemTypes: includeItemTypes, recursive: recursive,
            nameStartsWith: "Z", filters: filters
        )
        let (beforeLastLetter, lastLetter) = try await (beforeLastLetterTask, lastLetterTask)
        try Task.checkCancellation()
        guard let beforeLastLetter, let lastLetterCount = lastLetter else {
            PlozzLog.networking.error("Library alphabet count-only support changed during predicate probes")
            throw AppError.invalidResponse
        }
        // A nonempty library cannot be entirely before Z and entirely under Z.
        if total > 0, beforeLastLetter == total, lastLetterCount == total {
            PlozzLog.networking.info(
                "Library alphabet index unavailable: server returned the full count for disjoint alphabet filters"
            )
            return []
        }

        let limiter = ConcurrencyLimiter(limit: 6)
        var offsets: [String: Int] = ["Z": beforeLastLetter]
        try await withThrowingTaskGroup(of: (String, Int).self) { group in
            for letter in letters where letter != "Z" {
                group.addTask {
                    guard let count = try await limiter.run({
                        try await client.itemCount(
                            userID: userID, parentID: containerID,
                            includeItemTypes: includeItemTypes, recursive: recursive,
                            nameLessThan: letter, filters: filters
                        )
                    }) else {
                        PlozzLog.networking.error("Library alphabet count-only support changed during letter requests")
                        throw AppError.invalidResponse
                    }
                    return (letter, count)
                }
            }
            for try await (letter, count) in group { offsets[letter] = count }
        }
        var previous = 0
        for letter in letters {
            guard let offset = offsets[letter], offset >= previous, offset <= total else {
                PlozzLog.networking.error(
                    "Library alphabet offset rejected: letter=\(letter) offset=\(offsets[letter].map(String.init) ?? "missing") previous=\(previous) total=\(total)"
                )
                throw AppError.invalidResponse
            }
            previous = offset
        }
        guard lastLetterCount <= total - previous else {
            PlozzLog.networking.error(
                "Library alphabet final-letter count rejected: count=\(lastLetterCount) offset=\(previous) total=\(total)"
            )
            throw AppError.invalidResponse
        }

        let entries = LibraryLetterIndex.entries(
            lessThanOffsetsByLetter: offsets, totalCount: total, lastLetterCount: lastLetterCount,
            direction: sort.direction
        )
        PlozzLog.networking.info(
            "Library letter index: container=\(containerID) total=\(total) letters=\(entries.count) dir=\(sort.direction.rawValue)"
        )
        return entries
    }

    /// Picks the Jellyfin query strategy for a container kind. Typed libraries
    /// use the fast recursive/indexed path; folders/collections list direct
    /// children.
    static func query(forContainerKind kind: MediaItemKind) -> (recursive: Bool, includeItemTypes: [String]) {
        switch kind {
        case .movie: return (true, ["Movie"])
        case .series: return (true, ["Series"])
        case .mixedLibrary: return (true, ["Movie", "Series"])
        case .episode: return (true, ["Episode"])
        default: return (false, [])
        }
    }

    // MARK: Search

    public func libraryCandidates(for items: [MediaItem], kind mediaKind: MediaItemKind, excludingLibraries disabled: [String]) async throws -> [MediaItem] {
        guard items.count <= 20, mediaKind == .movie || mediaKind == .series else { throw AppError.invalidResponse }
        let ids = Set(items.compactMap { $0.providerID(.tmdb).flatMap(Int.init) }.filter { $0 > 0 }).sorted()
        guard !items.isEmpty, kind != .emby || !ids.isEmpty else { return [] }
        let type = mediaKind == .movie ? "Movie" : "Series"
        let roots: [String?]
        if disabled.isEmpty {
            roots = [nil]
        } else {
            roots = try await client.userViews(userID: session.userID).filter {
                !disabled.contains($0.Id) && ["", "mixed", mediaKind == .movie ? "movies" : "tvshows"].contains($0.CollectionType?.lowercased() ?? "")
            }.map(\.Id)
        }
        var records: [MediaItem] = []
        for root in roots {
            try Task.checkCancellation()
            if kind == .emby {
                records += try await client.embyCatalogCandidates(userID: session.userID, tmdbIDs: ids, type: type, parentID: root)
                    .map { map(item: $0).taggingLibrary(root) }
            } else {
                // Jellyfin ignores Emby's ID filter. Share the server budget across
                // rails, and let each rail refill only its own four pending slots.
                records += try await withThrowingTaskGroup(of: (Int, [MediaItem]).self) { group in
                    var iterator = items.indices.makeIterator()
                    func enqueue() {
                        guard let i = iterator.next() else { return }
                        group.addTask {
                            let hits = try await catalogSearchLimit.runUnlessCancelled {
                                try await catalogMatches(for: items[i], type: type, root: root)
                            }
                            return (i, hits)
                        }
                    }
                    for _ in 0..<Self.catalogSearchWidth { enqueue() }
                    var ordered = Array(repeating: [MediaItem](), count: items.count)
                    for try await (index, hits) in group {
                        try Task.checkCancellation()
                        ordered[index] = hits
                        enqueue()
                    }
                    return ordered.flatMap { $0 }
                }
            }
        }
        return records
    }

    private func catalogMatches(for item: MediaItem, type: String, root: String?) async throws -> [MediaItem] {
        for title in item.catalogLookupTitles {
            try Task.checkCancellation()
            let matches = try await client.searchItems(userID: session.userID, searchTerm: title,
                includeItemTypes: [type], limit: 20, parentID: root)
                .map { map(item: $0).taggingLibrary(root) }
                .filter { $0.locallyValidatedPlayableSource && HeroDiscoveryIdentityVerification.matches(item, $0) }
            if !matches.isEmpty { return matches }
        }
        return []
    }

    public func searchIncludingCredits(query: String, limit: Int, excludingLibraries disabled: [String]) async throws -> MediaSearchPage {
        let term = LibrarySearchQuery(query)
        try Task.checkCancellation()
        async let titleLookup = search(query: query, limit: limit, excludingLibraries: disabled)
        guard term.canSearchCredits, limit > 0 else { return try await .init(items: titleLookup) }

        var credits: [MediaItem] = []
        var records: [String: BaseItemDto] = [:]
        var creditFailure: Error?
        do {
            let parents: [String?] = disabled.isEmpty ? [nil] : try await libraries()
                .filter { !$0.isServerCollectionDirectory && !disabled.contains($0.id) }.map(\.id)
            guard !parents.isEmpty else { return try await .init(items: titleLookup) }
            try Task.checkCancellation()
            let people = try await client.matchingPeople(term.text, userID: session.userID, limit: min(limit, 6))
            records = Dictionary(people.filter { $0.Name.map(term.matchesPerson) == true }.map { ($0.Id, $0) },
                                 uniquingKeysWith: { first, _ in first })
            let personIDs = records.keys.sorted().joined(separator: ",")
            for parent in parents where !personIDs.isEmpty {
                try Task.checkCancellation()
                let page = try await client.itemsWithPerson(userID: session.userID, personID: personIDs,
                                                            limit: limit, parentID: parent, includeCredits: true)
                for card in try await mapCards(page) {
                    let item = card.taggingLibrary(parent)
                    // Person records alone don't prove membership in an enabled library.
                    guard item.people.contains(where: { records[$0.id] != nil && term.matchesPerson($0.name) }) else { continue }
                    credits.append(item)
                }
            }
        } catch let denial as AppError where denial.deniesLibraryAccess {
            throw denial
        } catch let error as AppError where !error.deniesLibraryAccess && !error.interruptsAccountReads {
            PlozzLog.networking.debug("MediaBrowser person search unavailable; retaining scoped title matches.")
        } catch {
            // A concurrent title denial takes precedence over a transient credit failure.
            creditFailure = error
        }
        var candidates = try await titleLookup
        try Task.checkCancellation()
        if let creditFailure { throw creditFailure }
        for item in credits {
            if let index = candidates.firstIndex(where: { $0.id == item.id }) {
                candidates[index].people = item.people
            } else { candidates.append(item) }
        }
        var page = MediaSearchPage(candidates: candidates, query: term, limit: limit)
        for index in page.people.indices {
            guard let record = records[page.people[index].id] else { continue }
            if page.people[index].imageURL == nil {
                page.people[index].imageURL = Self.imageURL(for: record, kind: .primary, maxWidth: 300, client: client)
            }
            if let id = record.ProviderIds?.first(where: { $0.key.lowercased() == "tmdb" })?.value,
               let number = Int(id), number > 0 {
                page.people[index].creditIdentity = "tmdb:person:\(number)"
            }
        }
        return page
    }

    public func search(query: String, limit: Int) async throws -> [MediaItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        return try await searchCandidates(trimmed, parentID: nil, limit: limit)
    }

    private func searchCandidates(_ query: String, parentID: String?, limit: Int) async throws -> [MediaItem] {
        let broad = try await mapCards(client.searchItems(
            userID: session.userID,
            searchTerm: query,
            includeItemTypes: ["Movie", "Series", "Episode"],
            limit: limit, parentID: parentID
        )).map { $0.taggingLibrary(parentID) }
        guard broad.count >= limit else { return broad }
        var candidates = broad
        var seen = Set(broad.map(\.id))
        // A whole page of episodes (or one prolific kind) is not evidence that
        // no film/series matches. Never widen a scoped request beyond its parent.
        for (kind, type) in [(MediaItemKind.movie, "Movie"), (.series, "Series")]
            where !broad.contains(where: {
                $0.kind == kind && $0.title.localizedCaseInsensitiveCompare(query) == .orderedSame
            }) {
            try Task.checkCancellation()
            do {
                let extra = try await client.searchItems(userID: session.userID, searchTerm: query,
                                                        includeItemTypes: [type], limit: limit, parentID: parentID)
                candidates += try await mapCards(extra.filter { seen.insert($0.Id).inserted }).map { $0.taggingLibrary(parentID) }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError),
                      (error as? AppError)?.interruptsAccountReads != true,
                      (error as? AppError)?.deniesLibraryAccess != true else { throw error }
                PlozzLog.networking.debug("MediaBrowser typed search unavailable; retaining scoped search results.")
            }
        }
        return Array(LibrarySearchQuery(query).ranked(candidates).prefix(limit))
    }

    /// Jellyfin search can't exclude a library and its results carry no library
    /// root, so app-wide disabled libraries are honoured by scoping the search to
    /// the *remaining enabled* libraries (`ParentId`) and tagging each hit. Only
    /// invoked when the account actually has a disabled library, so the common path
    /// stays a single unscoped query. Per-library requests are bounded and the
    /// merged result is deduped + capped.
    public func search(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> [MediaItem] {
        guard !disabledLibraryIDs.isEmpty else { return try await search(query: query, limit: limit) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        let disabled = Set(disabledLibraryIDs)
        let enabled = try await libraries().filter { !$0.isServerCollectionDirectory }
            .map(\.id).filter { !disabled.contains($0) }
        guard !enabled.isEmpty else { return [] }

        let limiter = ConcurrencyLimiter(limit: 4)
        let perLibrary: [[MediaItem]] = try await withThrowingTaskGroup(of: (Int, Result<[MediaItem], AppError>).self) { group in
            for (index, libraryID) in enabled.enumerated() {
                group.addTask {
                    try await limiter.run {
                        do {
                            return (index, .success(try await searchCandidates(trimmed, parentID: libraryID, limit: limit)))
                        } catch let error as AppError where !error.deniesLibraryAccess && !error.interruptsAccountReads {
                            return (index, .failure(error))
                        }
                    }
                }
            }
            var byIndex: [Int: [MediaItem]] = [:]
            var failure: AppError?
            for try await (index, outcome) in group {
                switch outcome {
                case let .success(items): byIndex[index] = items
                case let .failure(error):
                    PlozzLog.networking.debug("One enabled MediaBrowser library could not be searched.")
                    failure = error
                }
            }
            if byIndex.isEmpty, let failure { throw failure }
            return enabled.indices.compactMap { byIndex[$0] }
        }

        // Round-robin interleave across libraries for fair representation, dedup by
        // id, tag each hit with its owning library, then cap.
        var seen = Set<String>()
        var result: [MediaItem] = []
        let maxCount = perLibrary.map(\.count).max() ?? 0
        for offset in 0..<maxCount {
            for items in perLibrary where offset < items.count {
                let item = items[offset]
                if seen.insert(item.id).inserted { result.append(item) }
            }
        }
        return Array(LibrarySearchQuery(trimmed).ranked(result).prefix(limit))
    }

    // MARK: Playback

    public func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID, mediaSourceID: nil, forceTranscode: false)
    }

    public func playbackInfo(for itemID: String, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID, mediaSourceID: nil, forceTranscode: forceTranscode)
    }

    public func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await resolvePlayback(for: itemID, mediaSourceID: mediaSourceID, forceTranscode: forceTranscode)
    }

    private func validateStreamingDecision(
        _ info: PlaybackInfoResponse, route: ResponseDecodingDiagnostic.Route
    ) throws {
        guard let error = info.streamingError else { return }
        HTTPResponseDiagnostics.recordValidationFailure(.serverRejected, route: route, sourceCount: info.MediaSources.count)
        PlozzLog.playback.error("Server rejected streaming negotiation: \(error.diagnosticCode ?? "unspecified")")
        throw error
    }

    func resolvePlayback(
        for itemID: String, mediaSourceID: String?, forceTranscode: Bool,
        streaming: StreamingPlaybackOptions? = nil
    ) async throws -> PlaybackRequest {
        try await PlaybackPreparationDiagnostics.capture(provider: kind, operation: .negotiation) {
            try await negotiatePlayback(for: itemID, mediaSourceID: mediaSourceID,
                                        forceTranscode: forceTranscode, streaming: streaming)
        }
    }

    private func negotiatePlayback(
        for itemID: String, mediaSourceID: String?, forceTranscode: Bool,
        streaming: StreamingPlaybackOptions?
    ) async throws -> PlaybackRequest {
        try streaming?.quality.validate()
        try Task.checkCancellation()
        if streaming?.isCinemaPreview == true, !Self.validCinemaID(itemID) { throw AppError.invalidResponse }
        let handoff = kind == .jellyfin && streaming?.isCinemaPreview != true
            ? await filePresentations.take(itemID) : nil
        async let detailTask: BaseItemDto = if let handoff {
            handoff.detail
        } else {
            try await client.item(userID: session.userID, id: itemID, forPlayback: true)
        }
        let info = try await client.playbackInfo(
            userID: session.userID,
            itemID: itemID,
            mediaSourceID: mediaSourceID,
            mode: forceTranscode || streaming?.forceTranscoding == true ? .transcode : .auto,
            streaming: streaming
        )
        // Claim the decision before awaiting detail: detail failure must not
        // discard a session that the concurrent PlaybackInfo request created.
        var pendingSessionID = info.PlaySessionId
        do {
            try Task.checkCancellation()
            var detail = try await detailTask
            var facts = handoff?.facts
            if let handoff, info.streamingError == nil,
               let selected = Self.selectSource(mediaSourceID, for: itemID, in: info.MediaSources),
               !handoff.facts.covers(selected) {
                // Sparse or changed decisions still need the legacy track fallback.
                detail = try await client.item(userID: session.userID, id: itemID, forPlayback: true)
                facts = nil
            }
            let request = try await makePlaybackRequest(
                for: itemID, mediaSourceID: mediaSourceID, forceTranscode: forceTranscode,
                streaming: streaming, detail: detail, facts: facts, info: info,
                pendingSessionID: &pendingSessionID
            )
            try Task.checkCancellation()
            return request
        } catch {
            if let pendingSessionID { await releaseStreamingEncoding(pendingSessionID) }
            throw error
        }
    }

    private func makePlaybackRequest(
        for itemID: String, mediaSourceID: String?, forceTranscode: Bool,
        streaming: StreamingPlaybackOptions?, detail: BaseItemDto,
        facts: JellyfinFilePresentations.Facts?, info initialInfo: PlaybackInfoResponse, pendingSessionID: inout String?
    ) async throws -> PlaybackRequest {
        try Task.checkCancellation()
        var info = initialInfo
        var streaming = streaming
        try validateStreamingDecision(info, route: .playbackNegotiation)
        guard var source = Self.selectSource(mediaSourceID, for: itemID, in: info.MediaSources) else {
            let reason: ResponseValidationDiagnostic.Reason
            if info.MediaSources.isEmpty {
                reason = .emptySources
            } else if let mediaSourceID, !info.MediaSources.contains(where: { $0.Id == mediaSourceID }) {
                reason = .requestedSourceMissing
            } else {
                reason = .unavailablePlaceholder
            }
            HTTPResponseDiagnostics.recordValidationFailure(
                reason, route: .playbackNegotiation, sourceCount: info.MediaSources.count
            )
            PlozzLog.playback.error("The server did not return a playable matching source.")
            if streaming != nil || !info.MediaSources.isEmpty { throw StreamingQualityError.sourceUnavailable }
            throw AppError.notFound
        }
        if streaming?.isCinemaPreview == true {
            guard detail.Id == itemID, detail.isLocalCinemaVideo, source.isLocalCinemaSource else {
                throw StreamingQualityError.sourceUnavailable
            }
        }
        if let options = streaming {
            let tracks = (source.MediaStreams ?? detail.MediaStreams ?? []).filter { $0.Type == "Audio" }.map(map(stream:))
            streaming?.audioTrack = options.selectedAudio(in: tracks, sourceID: source.Id)
            let subtitles = (source.MediaStreams ?? detail.MediaStreams ?? []).filter { $0.Type == "Subtitle" }.map(map(stream:))
            let selected = options.selectedSubtitle(in: subtitles)
            streaming?.subtitleTrack = selected
            streaming?.subtitlesOff = selected == nil
        }
        let mustConvert = forceTranscode || (streaming.map { $0.forceTranscoding || !source.fits($0.quality) } ?? false)
        if mustConvert, source.SupportsTranscoding == false {
            HTTPResponseDiagnostics.recordValidationFailure(.conversionNotSupported, route: .playbackNegotiation)
            PlozzLog.playback.error("Server marked this source as unavailable for transcoding.")
            let originalSourceID = source.Id.flatMap {
                source.SupportsDirectPlay == true && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? $0 : nil
            }
            throw StreamingQualityError.conversionUnavailable(originalSourceID: originalSourceID)
        }
        if streaming != nil, !mustConvert, source.SupportsDirectPlay == true {
            source.TranscodingUrl = nil
        }
        if let streaming, mustConvert, source.TranscodingUrl == nil {
            if let oldSession = info.PlaySessionId {
                await releaseStreamingEncoding(oldSession)
                pendingSessionID = nil
            }
            try Task.checkCancellation()
            info = try await client.playbackInfo(
                userID: session.userID, itemID: itemID, mediaSourceID: source.Id ?? mediaSourceID,
                mode: .transcode, streaming: streaming
            )
            pendingSessionID = info.PlaySessionId
            try Task.checkCancellation()
            try validateStreamingDecision(info, route: .playbackNegotiation)
            guard let converted = Self.selectSource(source.Id ?? mediaSourceID, for: itemID, in: info.MediaSources),
                  converted.Id == source.Id, converted.TranscodingUrl != nil else {
                PlozzLog.playback.error("Server did not provide the requested bounded transcode.")
                throw StreamingQualityError.unavailable
            }

            source = converted
        }
        guard !mustConvert || source.TranscodingUrl != nil else {
            throw StreamingQualityError.unavailable
        }
        if streaming != nil, source.SupportsDirectPlay == false, source.TranscodingUrl == nil {
            throw StreamingQualityError.noCompatibleStream
        }
        if let streaming, source.TranscodingUrl != nil {
            source.TranscodingUrl = try source.boundedTranscodingURL(
                streaming, supportsHEVC: client.canRequestHEVC, forceVideoTranscode: mustConvert, provider: kind
            )
        }

        // Surface the server's direct-play-vs-transcode decision and, when it
        // transcodes, *why* (e.g. `SubtitleCodecNotSupported`). Logged before any
        // remux swap so it reflects the server's original `auto` decision —
        // invaluable for diagnosing needless transcodes (an HDR remux with a
        // default PGS subtitle forced a burn-in transcode that wouldn't play).
        if !forceTranscode, source.TranscodingUrl != nil {
            let reasons = source.TranscodeReasons?.joined(separator: ",") ?? "unknown"
            PlozzLog.playback.info(
                "Jellyfin chose transcode itemID=\(itemID) container=\(source.Container ?? "?") reasons=\(reasons)"
            )
        }

        // Capture the original source facts (true container + DoVi/HDR range)
        // BEFORE any remux swap below, so diagnostics and the native engine's
        // Dolby Vision display switch see the real source even if the server's
        // remux response describes the output container instead.
        let originalSource = source
        let originalContainer = source.Container
        let sourceRevision = Self.sourceRevision(itemID: itemID, source: originalSource)
        let detailSourceRevision = detail.MediaSources?
            .first { ($0.Id ?? itemID) == (originalSource.Id ?? itemID) }
            .map { Self.sourceRevision(itemID: itemID, source: $0) }
        // Different-revision detail headers cannot supply playback or remux evidence.
        let canReuseDetailStreams = kind != .emby
            || detailSourceRevision == nil || detailSourceRevision == sourceRevision
        let fallbackStreams = canReuseDetailStreams ? detail.MediaStreams ?? [] : []
        let originalStreams = source.MediaStreams ?? fallbackStreams

        // Track whether we deliberately swapped to a server **remux** (DirectStream,
        // video stream-copied) so diagnostics can report it as a lossless remux
        // rather than a quality-reducing re-encode.
        var didRemux = false

        // Native-only hosts still need container repair for DoVi MKV / hev1.
        // Aether owns that repair locally; overriding its direct-play decision
        // needlessly introduces another server negotiation and encoding session.
        let legacyRepair = !hybridEngineEnabled && streaming == nil
            && (Self.shouldRequestDoViRemux(source) || Self.shouldRequestHvc1Remux(source))
        let container = source.Container?.lowercased() ?? ""
        let externalRepair = streaming?.usesSystemVideoPresentation == true && !mustConvert
            && source.TranscodingUrl == nil && source.SupportsDirectStream != false
            && streaming?.subtitleTrack?.isBitmapSubtitle != true
            && (container.contains("matroska") || container.contains("mkv") || Self.shouldRequestHvc1Remux(source))
        if !forceTranscode, legacyRepair || externalRepair {
            let selectedSourceID = source.Id ?? mediaSourceID
            do {
                let remuxInfo = try await client.playbackInfo(
                    userID: session.userID, itemID: itemID, mediaSourceID: selectedSourceID,
                    mode: .remux, streaming: externalRepair ? streaming : nil
                )
                var candidate = Self.selectSource(selectedSourceID, for: itemID, in: remuxInfo.MediaSources)
                var rejection: String?
                // Jellyfin can advertise HLS through TranscodingUrl while setting
                // SupportsDirectStream to false for its separate HTTP direct-stream path.
                if remuxInfo.streamingError != nil {
                    rejection = "serverRejected"
                } else if candidate == nil || candidate?.Id != source.Id {
                    rejection = "sourceMismatch"
                } else if externalRepair, kind == .jellyfin, let offer = candidate {
                    do {
                        candidate?.TranscodingUrl = try offer.copyOnlyHLSURL(original: originalSource, audio: streaming?.audioTrack)
                    } catch {
                        rejection = error.rawValue
                        candidate = nil
                    }
                } else if externalRepair, candidate?.SupportsDirectStream != true {
                    rejection = "directStreamUnavailable"
                    candidate = nil
                }
                if remuxInfo.streamingError == nil,
                   let remuxSource = candidate,
                   remuxSource.Id == source.Id, remuxSource.TranscodingUrl != nil {
                    if let previousSession = pendingSessionID, previousSession != remuxInfo.PlaySessionId {
                        await releaseStreamingEncoding(previousSession)
                    }
                    info = remuxInfo
                    pendingSessionID = info.PlaySessionId
                    source = remuxSource
                    didRemux = true
                } else if let rejectedSession = remuxInfo.PlaySessionId, rejectedSession != pendingSessionID {
                    await releaseStreamingEncoding(rejectedSession)
                }
                if externalRepair {
                    HandoffDiagnostics.emit("homeview COPY_REPAIR accepted=\(didRemux) reason=\(rejection ?? (didRemux ? "accepted" : "missingURL"))")
                }
            } catch {
                if externalRepair { HandoffDiagnostics.emit("homeview COPY_REPAIR negotiationFailed=true") }
            }
            try Task.checkCancellation()
        }

        if kind == .emby, streaming?.quality.maximumBitrate == nil {
            try source.boundEmbyOriginalTranscodingBitrate()
        }

        if !didRemux {
            do {
                try source.requestSDRForH264Transcode(
                    provider: kind, forceVideoTranscode: forceTranscode || mustConvert
                )
            } catch {
                PlozzLog.playback.error("Unable to apply the H.264 transcode output range.")
                throw error
            }
        }

        let playbackLocator = try authenticatedPlaybackLocator(
            itemID: itemID,
            source: source,
            playSessionID: info.PlaySessionId,
            didRemux: didRemux
        )
        if streaming?.isCinemaPreview == true {
            guard source.isLocalCinemaSource, playbackLocator.resource.pathBase == .configuredBaseURL,
                  playbackLocator.resource.path.lowercased().hasPrefix("videos/\(itemID.lowercased())/") else {
                throw StreamingQualityError.sourceUnavailable
            }
        }
        if kind == .emby {
            await probeDescriptors.remember(itemID: itemID, sources: [originalSource])
        }
        let cachedProbe = kind == .emby
            ? await probeDescriptors.cachedResult(for: sourceRevision)
            : (completed: false, facts: nil)
        let confirmsAtmos = cachedProbe.completed
            && cachedProbe.facts?.audioIsAtmos == true
        var mappedItem = map(item: detail)
        if let facts {
            mappedItem.versions = facts.versions
            mappedItem.mediaInfo = facts.mediaInfo
        }
        // A title's runtime may describe another cut, so it cannot validate this file.
        mappedItem.runtime = JellyfinTicks.seconds(fromTicks: originalSource.RunTimeTicks)
            .flatMap { $0 > 0 ? $0 : nil }

        let streams = source.MediaStreams ?? fallbackStreams
        var audio = streams.filter { $0.`Type` == "Audio" }.map(map(stream:))
        var mappedSourceMetadata = Self.sourceMetadata(
            container: originalContainer,
            streams: originalStreams,
            sourceRevision: sourceRevision,
            fileSizeBytes: Self.fileSizeBytes(for: originalSource),
            declaredAudioLanguages: Self.declaredAudioLanguages(for: originalSource)
        )
        if cachedProbe.completed, let facts = cachedProbe.facts {
            let selectedSourceID = originalSource.Id ?? itemID
            let selectedMetadata = mappedSourceMetadata ?? MediaSourceMetadata(sourceRevision: sourceRevision)
            if !mappedItem.versions.isEmpty {
                mappedItem.selectedVersionID = selectedSourceID
            }
            if mappedItem.mediaInfo?.sourceRevision != sourceRevision {
                mappedItem.mediaInfo = selectedMetadata
            }
            mappedItem.versions = mappedItem.versions.map { version in
                guard version.id == selectedSourceID else { return version }
                var version = version
                if detailSourceRevision != sourceRevision {
                    // A stale detail response may describe the same file ID's
                    // old representation. Its flattened facts are not evidence
                    // for this playback revision, even when metadata is sparse.
                    version.width = selectedMetadata.video?.width
                    version.height = selectedMetadata.video?.height
                    version.bitrate = originalSource.Bitrate ?? selectedMetadata.video?.bitrate
                    version.sizeBytes = Self.fileSizeBytes(for: originalSource)
                    version.duration = originalSource.RunTimeTicks.map { TimeInterval($0) / 10_000_000 }
                    version.videoCodec = selectedMetadata.video?.codec
                    version.videoRange = selectedMetadata.video?.videoRangeType ?? selectedMetadata.video?.videoRange
                    version.audioCodec = selectedMetadata.audio?.codec
                    version.audioChannels = selectedMetadata.audio?.channels
                    version.audioProfile = selectedMetadata.audio?.profile
                    version.container = originalContainer
                }
                version.sourceMetadata = selectedMetadata
                return version
            }
            mappedItem = mappedItem.applyingSupplementalStreamFacts(facts)
            mappedSourceMetadata = facts.applying(to: selectedMetadata)
        }
        if confirmsAtmos {
            let targetIndex = audio.firstIndex {
                $0.isDefault && $0.codec?.lowercased() == "eac3"
            } ?? audio.firstIndex {
                $0.codec?.lowercased() == "eac3"
            }
            if let targetIndex {
                audio[targetIndex].isAtmos = true
            }
        }
        let sourceID = source.Id ?? itemID
        let subs = try streams.filter { $0.`Type` == "Subtitle" }.map { stream in
            try map(subtitleStream: stream, itemID: itemID, sourceID: sourceID)
        }
        // Probe-only DOVI is a display fact, not a profile/compatibility proof.
        // Keep the local-remux descriptor based on the original provider streams.
        let localRemuxSource = try? localRemuxSourceDescriptor(
            itemID: itemID,
            source: originalSource,
            originalContainer: originalContainer,
            originalStreams: originalStreams,
            playSessionID: info.PlaySessionId,
            referencePlaybackLocator: playbackLocator,
            durationSeconds: mappedItem.runtime
        )
        let originalFileLocator = try? authenticatedPlaybackLocator(
            itemID: itemID,
            source: originalSource,
            playSessionID: info.PlaySessionId,
            didRemux: false,
            forceDirect: true,
            purpose: .originalFile
        )

        mappedItem = projectingWatchHistory(mappedItem)
        var request = PlaybackRequest(
            item: mappedItem,
            playbackSource: .authenticatedHTTP(playbackLocator),
            playSessionID: info.PlaySessionId,
            audioTracks: audio,
            subtitleTracks: subs,
            startPosition: mappedItem.resumePosition ?? 0,
            isTranscoding: source.TranscodingUrl != nil,
            deliveryMode: Self.deliveryMode(transcoding: source.TranscodingUrl != nil, didRemux: didRemux),
            sourceMetadata: mappedSourceMetadata,
            originalFileSource: originalFileLocator.map {
                .authenticatedHTTP($0)
            },
            localRemuxSource: localRemuxSource,
            scrubPreview: scrubPreview(itemID: itemID, source: source, trickplay: detail.Trickplay),
            sourceProvider: kind,
            serverName: session.server.name,
            sourceFileName: PlaybackRequest.sourceFileName(from: originalSource.Path)
                ?? PlaybackRequest.sourceFileName(from: originalSource.Name)
        )
        request.audioSourceID = originalSource.Id
        if request.hasTransportAudioInventory, !request.audioTracks.contains(where: \.isDefault),
           let index = source.DefaultAudioStreamIndex, let row = request.audioTracks.firstIndex(where: { $0.id == index }) {
            request.audioTracks[row].isDefault = true
        }
        request.burnedInSubtitleTrackID = source.burnedInSubtitleTrackID
        request.serverDecision = source.playbackServerDecision(clientMaxBitrate: streaming?.quality.maximumBitrate)
        request.chapters = MediaChapter.normalized((detail.Chapters ?? []).enumerated().compactMap { index, chapter -> MediaChapter? in
            // Emby mixes skip boundaries into this array; those are not chapters.
            let marker = chapter.MarkerType?.lowercased() ?? ""
            guard marker.isEmpty || marker == "chapter" || marker == "none" else { return nil }
            guard let ticks = chapter.StartPositionTicks else {
                PlozzLog.playback.error("Ignoring Jellyfin/Emby chapter without a start position.")
                return nil
            }
            return MediaChapter(
                start: TimeInterval(ticks) / 10_000_000,
                title: chapter.Name,
                imageURL: chapter.ImageTag.flatMap { tag in
                    guard !tag.isEmpty else { return nil }
                    return client.chapterImageURL(itemID: detail.Id, index: index, tag: tag)
                }
            )
        }, duration: originalSource.RunTimeTicks.map { TimeInterval($0) / 10_000_000 } ?? mappedItem.runtime)
        request.scrubStillSource = request.originalFileSource
        if let streaming {
            request.streamingOptions = streaming
            request.streamingSessionID = info.PlaySessionId
            if request.isTranscoding {
                request.negotiatedStreamingVideoCodec = source.TranscodingUrl
                    .flatMap { URLComponents(string: $0)?.queryItems }
                    .flatMap { $0.first { $0.name.caseInsensitiveCompare("VideoCodec") == .orderedSame }?.value }
                    .flatMap { DirectPlayVideoCodec(rawValue: $0.lowercased()) }
                request.originalFileSource = nil
                request.localRemuxSource = nil
            }
        }
        return request
    }

    private func scrubPreview(
        itemID: String,
        source: MediaSourceInfo,
        trickplay: [String: [String: TrickplayInfoDto]]?
    ) -> ScrubPreviewSource? {
        if kind == .emby {
            return embyBIFPreview(itemID: itemID, mediaSourceID: source.Id)
        }
        return trickplayManifest(itemID: itemID, source: source, trickplay: trickplay)
            .map(ScrubPreviewSource.tiled)
    }

    /// Emby serves Roku BIF trickplay at `/Videos/{id}/index.bif`.
    private func embyBIFPreview(
        itemID: String,
        mediaSourceID: String?
    ) -> ScrubPreviewSource? {
        guard let resource = try? AuthenticatedHTTPResource(
            pathBase: .configuredBaseURL,
            path: "Videos/\(itemID)/index.bif",
            queryItems: [
                try AuthenticatedHTTPQueryItem(name: "Width", value: "320")
            ]
        ), let locator = try? AuthenticatedHTTPPlaybackLocator(
            provider: kind,
            accountID: accountID,
            credentialRevision: credentialRevision,
            itemID: itemID,
            mediaSourceID: mediaSourceID,
            deliveryMode: .directFile,
            formatHint: MediaFormatHint(container: "bif"),
            purpose: .scrubPreview,
            resource: resource
        ) else {
            return nil
        }
        return .plexBIF(resource: .authenticatedHTTP(locator))
    }

    private static func selectSource(
        _ mediaSourceID: String?, for itemID: String, in sources: [MediaSourceInfo]
    ) -> MediaSourceInfo? {
        sources.first { source in
            (mediaSourceID == nil || source.Id == mediaSourceID)
                && !isUnavailablePlaceholder(source, itemID: itemID)
        }
    }

    /// Builds a provider-agnostic `TrickplayManifest` from Jellyfin's per-source,
    /// per-width trickplay metadata, picking the highest-resolution thumbnail set
    /// available and pre-resolving every tile-image URL. Returns `nil` whenever
    /// the server hasn't generated usable trickplay for the item.
    func trickplayManifest(
        itemID: String,
        source: MediaSourceInfo,
        trickplay: [String: [String: TrickplayInfoDto]]?
    ) -> TrickplayManifest? {
        guard let trickplay, !trickplay.isEmpty else {
            PlozzLog.playback.debug("Jellyfin trickplay unavailable: no trickplay metadata itemID=\(itemID)")
            return nil
        }
        let requestedSourceID = source.Id ?? itemID
        let selectedSource: (id: String?, widthMap: [String: TrickplayInfoDto])? = {
            if let exact = trickplay[requestedSourceID], !exact.isEmpty {
                return (requestedSourceID, exact)
            }
            if let fallback = trickplay.first(where: { !$0.value.isEmpty }) {
                PlozzLog.playback.debug(
                    "Jellyfin trickplay source mismatch itemID=\(itemID) requested=\(requestedSourceID) fallback=\(fallback.key)"
                )
                return (fallback.key, fallback.value)
            }
            return nil
        }()
        guard let selectedSource else {
            PlozzLog.playback.debug("Jellyfin trickplay unavailable: no non-empty source map itemID=\(itemID)")
            return nil
        }
        let widthMap = selectedSource.widthMap
        // Highest available thumbnail width = best preview quality (servers
        // usually generate just one, so this is a safe default).
        let chosen = widthMap
            .compactMap { key, info -> (width: Int, info: TrickplayInfoDto)? in
                let width = Int(key) ?? Int(key.prefix(while: { $0.isNumber }))
                guard let width else { return nil }
                return (width, info)
            }
            .max { $0.width < $1.width }
        guard chosen != nil else {
            PlozzLog.playback.debug(
                "Jellyfin trickplay unavailable: width keys not parseable itemID=\(itemID) keys=\(Array(widthMap.keys).sorted())"
            )
            return nil
        }
        guard let chosen,
              let thumbWidth = chosen.info.Width, thumbWidth > 0,
              let thumbHeight = chosen.info.Height, thumbHeight > 0,
              let tileColumns = chosen.info.TileWidth, tileColumns > 0,
              let tileRows = chosen.info.TileHeight, tileRows > 0,
              let count = chosen.info.ThumbnailCount, count > 0,
              let interval = chosen.info.Interval, interval > 0
        else {
            PlozzLog.playback.debug(
                "Jellyfin trickplay unavailable: invalid geometry itemID=\(itemID) sourceID=\(selectedSource.id ?? "<none>")"
            )
            return nil
        }

        let perTile = tileColumns * tileRows
        let tileCount = (count + perTile - 1) / perTile
        let tileSourceID: String? = {
            guard let id = selectedSource.id, !id.isEmpty else { return nil }
            return id
        }()
        let tileResources = (0..<tileCount).compactMap { tileIndex in
            try? trickplayTileResource(
                itemID: itemID,
                mediaSourceID: tileSourceID,
                width: chosen.width,
                tileIndex: tileIndex
            )
        }
        guard tileResources.count == tileCount else {
            PlozzLog.playback.debug(
                "Jellyfin trickplay unavailable: tile resource generation mismatch itemID=\(itemID) expected=\(tileCount) got=\(tileResources.count)"
            )
            return nil
        }

        return TrickplayManifest(
            thumbnailWidth: thumbWidth,
            thumbnailHeight: thumbHeight,
            tileColumns: tileColumns,
            tileRows: tileRows,
            thumbnailCount: count,
            intervalMs: interval,
            tileResources: tileResources
        )
    }

    private func trickplayTileResource(
        itemID: String,
        mediaSourceID: String?,
        width: Int,
        tileIndex: Int
    ) throws -> ScrubPreviewResource {
        var pathComponents = URLComponents()
        pathComponents.path =
            "/Videos/\(itemID)/Trickplay/\(width)/\(tileIndex).jpg"
        var queryItems: [AuthenticatedHTTPQueryItem] = []
        if let mediaSourceID, !mediaSourceID.isEmpty {
            queryItems.append(
                try AuthenticatedHTTPQueryItem(
                    name: "mediaSourceId",
                    value: mediaSourceID
                )
            )
        }
        let resource = try AuthenticatedHTTPResource(
            pathBase: .configuredBaseURL,
            path: String(
                pathComponents.percentEncodedPath.drop(while: { $0 == "/" })
            ),
            queryItems: queryItems
        )
        return .authenticatedHTTP(
            try AuthenticatedHTTPPlaybackLocator(
                provider: kind,
                accountID: accountID,
                credentialRevision: credentialRevision,
                itemID: itemID,
                mediaSourceID: mediaSourceID,
                deliveryMode: .directFile,
                formatHint: MediaFormatHint(container: "jpg"),
                purpose: .scrubPreview,
                resource: resource
            )
        )
    }

    /// Classifies how the server is delivering the stream for the diagnostics
    /// overlay. We can only assert a **remux** (lossless, video stream-copied)
    /// when we deliberately requested DirectStream and the server honored it with
    /// a `TranscodingUrl` (`didRemux`). Any other `TranscodingUrl` came from the
    /// server's own `auto`/forced decision, which may re-encode — so we
    /// conservatively label it `transcode` rather than over-claiming "lossless".
    static func deliveryMode(transcoding: Bool, didRemux: Bool) -> PlaybackDiagnostics.PlaybackMode {
        if !transcoding { return .directPlay }
        return didRemux ? .remux : .transcode
    }

    /// Whether to ask the server to remux (rather than direct-play) this source so
    /// it reaches AVPlayer for true Dolby Vision. True only for a **Dolby Vision
    /// HEVC stream in a Matroska container with Apple-compatible audio** that the
    /// server currently wants to direct-play (no `TranscodingUrl`). Those are the
    /// sources where a container-only remux lets a native-only host open the file.
    /// Decoder-backed hosts handle the container locally and do not use this path.
    /// HEVC + Apple-compatible audio is required so the server can stream-copy both
    /// tracks; otherwise forcing direct-play off would trigger a wasteful transcode.
    static func shouldRequestDoViRemux(_ source: MediaSourceInfo) -> Bool {
        // Only intervene when the server chose direct play (raw container).
        guard source.TranscodingUrl == nil else { return false }

        let container = (source.Container ?? "").lowercased()
        let isMatroska = container.contains("mkv")
            || container.contains("matroska")
            || container.contains("webm")
        guard isMatroska else { return false }

        let streams = source.MediaStreams ?? []
        let video = streams.first { $0.`Type` == "Video" }
        guard (video?.Codec ?? "").lowercased() == "hevc" else { return false }
        guard (video?.VideoRangeType ?? "").uppercased().hasPrefix("DOVI") else { return false }

        let audio = streams.first { $0.`Type` == "Audio" && ($0.IsDefault ?? false) }
            ?? streams.first { $0.`Type` == "Audio" }
        // No audio → still safe to remux video-only.
        guard let audioCodec = audio?.Codec?.lowercased() else { return true }
        let appleCompatibleAudio: Set<String> = ["aac", "ac3", "eac3", "alac", "mp3", "flac", "opus"]
        return appleCompatibleAudio.contains(audioCodec)
    }

    /// Whether to ask the server to remux (rather than direct-play) an HEVC source
    /// tagged `hev1` on a native-only host. AVPlayer's direct-file path can play
    /// audio without video for in-band parameter sets. Jellyfin's
    /// fMP4 HLS remux stream-copies the bitstream and re-tags it to `hvc1`
    /// (`-c copy -tag:v hvc1`) — lossless, no re-encode — which AVPlayer then
    /// renders. True only for a **`hev1` HEVC stream in an Apple/MP4-family
    /// container** the server currently wants to direct-play. `hev1` in Matroska
    /// is excluded: it routes to the on-device hybrid engine (which decodes `hev1`
    /// directly), so no remux is needed.
    static func shouldRequestHvc1Remux(_ source: MediaSourceInfo) -> Bool {
        // Only intervene when the server chose direct play (raw container).
        guard source.TranscodingUrl == nil else { return false }

        let container = (source.Container ?? "").lowercased()
        let isMatroska = container.contains("mkv")
            || container.contains("matroska")
            || container.contains("webm")
        guard !isMatroska else { return false }

        let streams = source.MediaStreams ?? []
        let video = streams.first { $0.`Type` == "Video" }
        let codec = (video?.Codec ?? "").lowercased()
        guard codec == "hevc" || codec == "h265" else { return false }
        guard (video?.CodecTag ?? "").lowercased() == "hev1" else { return false }

        let audio = streams.first { $0.`Type` == "Audio" && ($0.IsDefault ?? false) }
            ?? streams.first { $0.`Type` == "Audio" }
        // No audio → still safe to remux video-only.
        guard let audioCodec = audio?.Codec?.lowercased() else { return true }
        let appleCompatibleAudio: Set<String> = ["aac", "ac3", "eac3", "alac", "mp3", "flac", "opus"]
        return appleCompatibleAudio.contains(audioCodec)
    }

    /// Builds provider-agnostic source facts (codec/HDR/resolution/channels/…)
    /// from the original file's media streams, so the diagnostics overlay stays
    /// accurate even when the server transcodes to a metadata-poor HLS stream.
    static func sourceMetadata(
        container: String?,
        streams: [MediaStreamDto],
        sourceRevision: String? = nil,
        fileSizeBytes: Int64? = nil,
        fileName: String? = nil,
        declaredAudioLanguages: [String] = []
    ) -> MediaSourceMetadata? {
        let video = streams.first { $0.`Type` == "Video" }
        let audio = streams.first { ($0.`Type` == "Audio") && ($0.IsDefault ?? false) }
            ?? streams.first { $0.`Type` == "Audio" }
        let subtitle = streams.first { ($0.`Type` == "Subtitle") && ($0.IsDefault ?? false) }
            ?? streams.first { $0.`Type` == "Subtitle" }

        let videoStream = video.map { v in
            let rangeType = normalizedVideoRangeType(for: v)
            return MediaSourceMetadata.VideoStream(
                codec: v.Codec,
                codecTag: v.CodecTag,
                profile: v.Profile,
                isInterlaced: v.IsInterlaced,
                width: v.Width,
                height: v.Height,
                displayAspectRatio: v.AspectRatio?.value,
                bitDepth: v.BitDepth,
                bitrate: v.BitRate,
                frameRate: v.RealFrameRate ?? v.AverageFrameRate,
                videoRange: v.VideoRange,
                videoRangeType: rangeType,
                colorTransfer: v.ColorTransfer,
                dolbyVisionProfile: Self.dolbyVisionProfile(
                    for: rangeType,
                    extendedSubType: v.ExtendedVideoSubType
                )
            )
        }
        let audioStream = audio.map { a in
            MediaSourceMetadata.AudioStream(
                codec: a.Codec,
                profile: MediaSourceMetadata.audioProfile(a.Profile, displayTitles: [a.DisplayTitle, a.Title]),
                channels: a.Channels,
                channelLayout: a.ChannelLayout,
                sampleRate: a.SampleRate,
                bitrate: a.BitRate,
                language: a.Language
            )
        }
        let subtitleStream = subtitle.map { s in
            MediaSourceMetadata.SubtitleStream(
                codec: s.Codec,
                language: s.Language,
                title: s.DisplayTitle
            )
        }

        var audioLanguages = streams.filter { $0.`Type` == "Audio" }.compactMap(\.Language)
        for language in declaredAudioLanguages
        where !audioLanguages.contains(where: { LanguageMatch.matches($0, language) }) {
            audioLanguages.append(language)
        }
        let metadata = MediaSourceMetadata(
            container: container,
            fileSizeBytes: fileSizeBytes,
            fileName: fileName,
            sourceRevision: sourceRevision,
            video: videoStream,
            audio: audioStream,
            subtitle: subtitleStream,
            audioLanguages: audioLanguages
        )
        return metadata.isEmpty ? nil : metadata
    }

    /// Bridges Emby's `ExtendedVideoType` onto the canonical range tokens the
    /// provider-agnostic badge and playback layers already consume for Jellyfin.
    static func normalizedVideoRangeType(for stream: MediaStreamDto) -> String? {
        switch (stream.ExtendedVideoType ?? "").uppercased() {
        case "DOLBYVISION":
            let dovi = embyDolbyVisionInfo(stream.ExtendedVideoSubType)
            switch dovi.compatibilityID {
            case 1:
                let range = (stream.VideoRangeType ?? "").uppercased()
                return range.contains("HDR10PLUS") || range.contains("HDR10+")
                    ? "DOVIWithHDR10Plus" : "DOVIWithHDR10"
            case 2: return "DOVIWithSDR"
            case 4: return "DOVIWithHLG"
            case 0: return "DOVI"
            default:
                // Profile 8 alone does not distinguish HDR10, HLG and SDR bases.
                if dovi.profile == 7 {
                    return "DOVIWithHDR10"
                }
                return "DOVI"
            }
        case "HDR10PLUS":
            return "HDR10Plus"
        case "HDR10":
            return "HDR10"
        case "HYPERLOGGAMMA":
            return "HLG"
        case "", "NONE":
            return stream.VideoRangeType
        default:
            return stream.VideoRangeType ?? stream.ExtendedVideoType
        }
    }

    static func dolbyVisionProfile(
        for videoRangeType: String?,
        extendedSubType: String? = nil
    ) -> Int? {
        if let profile = embyDolbyVisionInfo(extendedSubType).profile {
            return profile
        }
        switch (videoRangeType ?? "").uppercased() {
        case "DOVIWITHHDR10", "DOVIWITHHDR10PLUS", "DOVIWITHHDR10+", "DOVIWITHHLG", "DOVIWITHSDR":
            return 8
        case "DOVI", "DOLBYVISION":
            return 5
        default:
            return nil
        }
    }

    /// Emby's subtype tokens are `DoviProfileXY`, where X is the Dolby Vision
    /// profile and Y is the base-layer compatibility id (0 none, 1 HDR10,
    /// 2 SDR, 4 HLG). Current Emby enum values are always two digits.
    private static func embyDolbyVisionInfo(
        _ extendedSubType: String?
    ) -> (profile: Int?, compatibilityID: Int?) {
        guard let extendedSubType else { return (nil, nil) }
        let digits = extendedSubType
            .uppercased()
            .replacingOccurrences(of: "DOVIPROFILE", with: "")
        guard digits.count == 2 else { return (nil, nil) }
        return (
            digits.first.flatMap { Int(String($0)) },
            digits.last.flatMap { Int(String($0)) }
        )
    }

    public func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        try await reportPlayback(progress, event: event, origin: "provider-report")
    }

    private func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent, origin: String) async throws {
        try await client.reportPlaybackProgress(progress, event: event, origin: origin)
        // On stop, also release any server-side transcode job for this session.
        // Best-effort: cleanup failure must not surface as a playback error.
        if event == .stop, let playSessionID = progress.playSessionID, !playSessionID.isEmpty {
            try? await client.stopActiveEncoding(playSessionID: playSessionID, origin: "playback-stop-report")
        }
    }

    public func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? {
        client.imageURL(itemID: itemID, kind: kind, maxWidth: maxWidth)
    }

    public func reauthenticatedImageURL(
        _ persistedURL: URL,
        maxWidth: Int?
    ) -> URL? {
        guard let path = artworkPath(persistedURL) else { return nil }
        guard MediaProviderURLIdentity.isJellyfinArtworkResourcePath(path)
        else { return nil }
        let baseURL: URL
        let token: String
        if let connectionToken = client.embyConnectionToken {
            guard let resolved = connectionToken.current, let confirmed = client.addressResolver?.confirmed else { return nil }
            baseURL = confirmed
            token = resolved
        } else {
            baseURL = client.baseURL
            token = session.accessToken
        }
        guard var components = URLComponents(
            url: baseURL,
            resolvingAgainstBaseURL: false
        ) else { return nil }
        var basePath = components.path
        while basePath.count > 1, basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        if basePath == "/" { basePath = "" }
        components.path = basePath + path
        var query = URLComponents(
            url: persistedURL,
            resolvingAgainstBaseURL: false
        )?.queryItems?.filter {
            ![
                "api_key", "x-emby-token", "x-mediabrowser-token"
            ].contains($0.name.lowercased())
        } ?? []
        if let maxWidth {
            query.removeAll { $0.name.lowercased() == "maxwidth" }
            // Match itemImageURL's order so re-signing a tagged image keeps
            // its credential-free URL (and artwork provenance) stable.
            query.insert(URLQueryItem(name: "maxWidth", value: String(maxWidth)), at: 0)
        }
        query.append(URLQueryItem(
            name: "api_key",
            value: token
        ))
        components.queryItems = query
        return components.url
    }

    public func ownsPersistedImageURL(_ persistedURL: URL) -> Bool {
        guard let path = artworkPath(persistedURL) else { return false }
        return MediaProviderURLIdentity.isJellyfinArtworkResourcePath(path)
    }

    private func artworkPath(_ url: URL) -> String? {
        let addresses = connectionAddresses
        if addresses.count == 1, let base = addresses.first {
            return MediaProviderURLIdentity.relativeResourcePath(of: url, under: base)
        }
        guard let base = MediaProviderURLIdentity.matchingBaseURL(for: url, among: addresses) else { return nil }
        return MediaProviderURLIdentity.relativeResourcePath(of: url, under: base)
    }

    // MARK: Subtitles
    public func remoteSubtitleSearch(itemID: String, language: String, preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle] {
        // Jellyfin's RemoteSearch endpoint takes only a language; the SDH/Forced
        // preference is applied client-side over the returned candidates.
        try await client.remoteSubtitleSearch(itemID: itemID, language: language).map(map(remoteSubtitle:))
    }

    public func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws {
        try await client.downloadRemoteSubtitle(itemID: itemID, subtitleID: subtitleID)
    }

    /// The item's current subtitle tracks (text sidecars get delivery sources),
    /// fetched via a plain item lookup — no `PlaybackInfo`/transcode. Used to
    /// observe a just-downloaded subtitle so it can be hot-loaded.
    public func subtitleTracks(forItemID itemID: String) async throws -> [MediaTrack] {
        try await subtitleTracks(context: .init(itemID: itemID))
    }

    public func subtitleTracks(context: RemoteSubtitleContext) async throws -> [MediaTrack] {
        let dto = try await client.item(userID: session.userID, id: context.itemID)
        let source: MediaSourceInfo?
        if let sourceID = context.mediaSourceID {
            guard let selected = dto.MediaSources?.first(where: { $0.Id == sourceID }) else {
                throw AppError.notFound
            }
            source = selected
        } else {
            source = dto.MediaSources?.first
        }
        let sourceID = source?.Id ?? context.itemID
        let streams = source?.MediaStreams ?? (context.mediaSourceID == nil ? dto.MediaStreams : nil) ?? []
        return try streams
            .filter { $0.`Type` == "Subtitle" }
            .map { try map(subtitleStream: $0, itemID: context.itemID, sourceID: sourceID) }
    }

    // MARK: - Mapping

    private static func isUnavailablePlaceholder(_ source: MediaSourceInfo, itemID: String) -> Bool {
        // Compatible servers can encode a negative lookup as a nominal MKV source
        // with invented tracks instead of returning PlaybackInfo.ErrorCode.
        guard source.Id == itemID, let name = source.Name else { return false }
        if source.IsRemote == true, name.hasPrefix("No streams · ") { return true }
        // Others offer a short "No streams found" clip at an address no library file has.
        return name == "No streams found"
            && (source.Path == "/videos/no-streams" || source.Path?.hasPrefix("/remux/") == true)
    }

    func authenticatedPlaybackLocator(
        itemID: String,
        source: MediaSourceInfo,
        playSessionID: String?,
        didRemux: Bool,
        forceDirect: Bool = false,
        purpose: AuthenticatedHTTPResourcePurpose = .mediaStream
    ) throws -> AuthenticatedHTTPPlaybackLocator {
        guard !Self.isUnavailablePlaceholder(source, itemID: itemID) else {
            PlozzLog.playback.error("Refusing to open the server's unavailable-source placeholder.")
            throw StreamingQualityError.sourceUnavailable
        }
        let sourceID = source.Id ?? itemID
        guard !forceDirect, let transcoding = source.TranscodingUrl else {
            return try directFileLocator(
                itemID: itemID, sourceID: sourceID, container: source.Container, tag: source.ETag,
                playSessionID: playSessionID, purpose: purpose
            )
        }
        return try AuthenticatedHTTPPlaybackLocator(
            provider: kind,
            accountID: accountID,
            credentialRevision: credentialRevision,
            itemID: itemID,
            mediaSourceID: sourceID,
            deliveryMode: didRemux ? .serverRemux : .serverTranscode,
            formatHint: MediaFormatHint(container: source.Container ?? "mp4"),
            purpose: purpose,
            resource: try credentialFreeResource(fromServerPath: transcoding),
            playSessionID: playSessionID
        )
    }

    private func directFileLocator(
        itemID: String, sourceID: String, container: String?, tag: String?,
        playSessionID: String?, purpose: AuthenticatedHTTPResourcePurpose
    ) throws -> AuthenticatedHTTPPlaybackLocator {
        let container = container ?? "mp4"
        var query = [
            try AuthenticatedHTTPQueryItem(name: "static", value: "true"),
            try AuthenticatedHTTPQueryItem(name: "mediaSourceId", value: sourceID)
        ]
        if let tag, !tag.isEmpty {
            query.append(try AuthenticatedHTTPQueryItem(name: "tag", value: tag))
        }
        return try AuthenticatedHTTPPlaybackLocator(
            provider: kind,
            accountID: accountID,
            credentialRevision: credentialRevision,
            itemID: itemID,
            mediaSourceID: sourceID,
            deliveryMode: .directFile,
            formatHint: MediaFormatHint(container: container),
            purpose: purpose,
            resource: try AuthenticatedHTTPResource(
                pathBase: .configuredBaseURL,
                path: "Videos/\(itemID)/stream.\(container)",
                queryItems: query
            ),
            playSessionID: playSessionID
        )
    }

    private func localRemuxSourceDescriptor(
        itemID: String,
        source: MediaSourceInfo,
        originalContainer: String?,
        originalStreams: [MediaStreamDto],
        playSessionID: String?,
        referencePlaybackLocator: AuthenticatedHTTPPlaybackLocator,
        durationSeconds: TimeInterval?
    ) throws -> LocalRemuxSourceDescriptor? {
        guard let metadata = Self.sourceMetadata(container: originalContainer, streams: originalStreams) else {
            return nil
        }
        let originalLocator = try authenticatedPlaybackLocator(
            itemID: itemID,
            source: source,
            playSessionID: playSessionID,
            didRemux: false,
            forceDirect: true,
            purpose: .originalFile
        )
        return LocalRemuxSourceDescriptor(
            itemID: itemID,
            mediaSourceID: source.Id,
            provider: kind,
            originalSource: .authenticatedHTTP(originalLocator),
            referencePlaybackSource: .authenticatedHTTP(referencePlaybackLocator),
            durationSeconds: durationSeconds,
            byteRangeSupported: true,
            sourceMetadata: metadata
        )
    }

    func credentialFreeResource(
        fromServerPath value: String
    ) throws -> AuthenticatedHTTPResource {
        guard let components = URLComponents(string: value),
              !components.percentEncodedPath.isEmpty else {
            throw AppError.invalidResponse
        }
        let pathBase: AuthenticatedHTTPResource.PathBase
        let path: String
        if components.scheme != nil {
            if let url = components.url,
               let base = MediaProviderURLIdentity.matchingBaseURL(
                for: url, among: connectionAddresses),
               let relative = MediaProviderURLIdentity.relativeEncodedResourcePath(of: url, under: base) {
                pathBase = .configuredBaseURL
                path = relative
            } else {
                pathBase = .serverRoot
                path = components.percentEncodedPath
            }
        } else {
            pathBase = .configuredBaseURL
            path = String(
                components.percentEncodedPath.drop(while: { $0 == "/" })
            )
        }
        var queryItems: [AuthenticatedHTTPQueryItem] = []
        for item in components.queryItems ?? [] {
            guard !item.name.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty else {
                continue
            }
            let normalized = item.name.lowercased()
            if normalized == "api_key" || normalized == "apikey"
                || normalized == "playsessionid" {
                continue
            }
            queryItems.append(
                try AuthenticatedHTTPQueryItem(name: item.name, value: item.value)
            )
        }
        return try AuthenticatedHTTPResource(
            pathBase: pathBase,
            path: path,
            queryItems: queryItems
        )
    }

    static func episodeOrdering(_ value: String?) -> EpisodeOrdering? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch value.lowercased().filter({ !" -_".contains($0) }) {
        case "default", "defaultorder": return .tvdbDefault
        case "aired", "airedorder", "official", "officialorder": return .aired
        case "dvd", "dvdorder", "altdvd": return .dvd
        case "absolute", "absoluteorder", "abso": return .absolute
        case "alternate", "alternateorder", "alttwo", "streaming", "streamingorder": return .alternate
        case "regional", "regionalorder", "production", "productionorder": return .regional
        default: return .unknown
        }
    }

    func mapCards(_ records: [BaseItemDto]) async throws -> [MediaItem] {
        // Emby already omits specials from the series unplayed count.
        guard kind == .jellyfin, SeriesSpecialsIndex.shouldLoad,
              trackerWatchHistory?.enabled != true else { return records.map(map(item:)) }
        let series = Set(records.compactMap { dto -> String? in
            guard dto.Type == "Series", (dto.RecursiveItemCount ?? 0) > 1,
                  (dto.UserData?.UnplayedItemCount ?? 0) > 0 else { return nil }
            return dto.Id
        })
        guard !series.isEmpty else { return records.map(map(item:)) }
        let counts = try await specials.counts(for: series, page: { start, limit in
            try await client.specialSeasons(userID: session.userID, start: start, limit: limit)
        }, read: { ids in
            try await client.specialSeasonCounts(userID: session.userID, ids: ids)
        })
        return records.map { dto in
            let item = map(item: dto)
            guard let special = counts[dto.Id],
                  let all = SeriesEpisodeCounts(total: dto.RecursiveItemCount, remaining: item.unwatchedEpisodeCount),
                  let regular = all.excluding(special) else { return item }
            return regular.applying(to: item)
        }
    }

    func map(item dto: BaseItemDto) -> MediaItem {
        let kind = Self.kind(forItemType: dto.`Type`)
        if self.kind == .emby {
            PlozzLog.playback.debug(
                "Emby metadata item=\(dto.Id) top=[\(Self.technicalStreamSummary(dto.MediaStreams))] "
                    + "sources=[\(Self.technicalSourceSummary(dto.MediaSources))]"
            )
        }
        let resumePosition = JellyfinTicks.seconds(fromTicks: dto.UserData?.PlaybackPositionTicks)
        let serverPlayed = dto.UserData?.Played ?? false
        let isRewatching = (resumePosition ?? 0) > 0

        // A container — a series or a season — reports progress as a count of
        // *unplayed* children, not a percentage: Jellyfin only sets
        // `PlayedPercentage` on leaves that carry a playback position. Without
        // reading the count, a part-watched season is indistinguishable from an
        // untouched one, and "which season is the viewer on" falls through to
        // "the first unwatched" — Season 1 — however far in they are.
        let isContainer = kind == .series || kind == .season
        let childCount = dto.ChildCount ?? 0
        let watchedChildren: Int? = {
            guard isContainer, childCount > 0,
                  let unplayed = dto.UserData?.UnplayedItemCount
            else { return nil }
            return max(0, childCount - unplayed)
        }()
        let playedPercentage: Double? = {
            if let percentage = dto.UserData?.PlayedPercentage { return percentage / 100.0 }
            // Only when something has actually been watched: a 0 would be a
            // non-nil "no progress", which reads downstream as a progress bar
            // pinned at empty on every untouched season.
            guard let watched = watchedChildren, watched > 0 else { return nil }
            return min(1, Double(watched) / Double(childCount))
        }()
        let hasContainerHistory = isContainer
            && ((playedPercentage ?? 0) > 0 || (watchedChildren ?? 0) > 0)
        // Jellyfin computes a leaf's `PlayedPercentage` as position ÷ runtime, so
        // a response carrying both a playback position and a percentage has
        // already told us the runtime even when it omits `RunTimeTicks`. Recover
        // it rather than dropping it: the card draws its progress bar from the
        // percentage alone, so without this it shows a bar it cannot label — which
        // is how a Continue Watching card ended up reading "S1, E2" with no
        // duration beside a bar showing real progress.
        //
        // Containers are untouched by design. A series' percentage is a count of
        // watched episodes and comes with no position, so nothing is inferred and
        // a series goes on having no runtime, which is correct — it doesn't have
        // one.
        let runtime = JellyfinTicks.seconds(fromTicks: dto.RunTimeTicks)
            .flatMap { $0 > 0 ? $0 : nil }
            ?? (trackerWatchHistory?.enabled == true ? nil : Self.runtimeInferredFromProgress(
                position: resumePosition,
                fraction: playedPercentage
            ))
        let item = MediaItem(
            id: dto.Id,
            title: dto.Name ?? "Untitled",
            originalTitle: dto.OriginalTitle,
            seriesStatus: kind == .series ? dto.Status.flatMap(MediaSeriesStatus.init(providerValue:)) : nil,
            kind: kind,
            isTrailer: dto.Type == "Trailer" || MediaExtraKind(rawProviderValue: dto.ExtraType) == .trailer,
            overview: dto.Overview,
            parentTitle: dto.SeriesName ?? dto.SeasonName,
            // A season's own ordinal is its `IndexNumber`; for an episode that field
            // is the episode number and the season number is the parent's index.
            // Populating `seasonNumber` for season items lets SeriesDetailView match a
            // target season by NUMBER across servers (per-server season ids differ)
            // instead of collapsing to the first season.
            seasonNumber: kind == .episode ? dto.ParentIndexNumber : (kind == .season ? dto.IndexNumber : nil),
            episodeNumber: kind == .episode ? dto.IndexNumber : nil,
            episodeNumberEnd: kind == .episode ? dto.IndexNumberEnd : nil,
            episodeOrdering: Self.episodeOrdering(dto.DisplayOrder),
            productionYear: dto.ProductionYear,
            // Snapped, not taken at face value: Jellyfin transmits a bare premiere
            // DAY as an instant already shifted by the server's own zone, so an
            // eastern server's 14 April arrives as 13 April in UTC. See
            // `MediaItem.calendarDayReleaseDate(snapping:)`.
            releaseDate: MediaItem.calendarDayReleaseDate(
                snapping: Self.parseDate(dto.PremiereDate)
            ),
            officialRating: dto.OfficialRating,
            genres: dto.Genres ?? [],
            people: Self.people(from: dto, client: client),
            studios: dto.Studios?.compactMap(\.Name).filter { !$0.isEmpty } ?? [],
            tags: dto.tagNames,
            taglines: dto.Taglines ?? [],
            seriesID: dto.SeriesId ?? (kind == .season ? dto.ParentId : nil),
            seasonID: dto.SeasonId,
            runtime: runtime,
            resumePosition: resumePosition,
            playedPercentage: playedPercentage,
            unwatchedEpisodeCount: isContainer
                ? dto.UserData?.UnplayedItemCount.flatMap { $0 >= 0 ? $0 : nil } : nil,
            isPlayed: serverPlayed && !isRewatching,
            hasBeenPlayed: serverPlayed || hasContainerHistory,
            posterURL: Self.imageURL(for: dto, kind: .primary, maxWidth: 500, client: client),
            primaryImageAspectRatio: dto.PrimaryImageAspectRatio,
            seriesPosterURL: dto.SeriesId.flatMap {
                client.imageURL(itemID: $0, kind: .primary, maxWidth: 500, tag: dto.SeriesPrimaryImageTag)
            },
            backdropURL: Self.imageURL(for: dto, kind: .backdrop, maxWidth: 1280, client: client),
            heroBackdropURL: Self.imageURL(for: dto, kind: .backdrop, maxWidth: 3840, client: client),
            fallbackArtworkURL: dto.SeriesId.flatMap { seriesID in
                // Inherited images can belong to a season rather than the series.
                let tag = dto.ParentBackdropItemId == seriesID ? dto.ParentBackdropImageTags?.first : nil
                return client.imageURL(itemID: seriesID, kind: .backdrop, maxWidth: 1280, tag: tag)
            },
            logoURL: Self.logoURL(for: dto, client: client),
            ratings: Self.ratings(from: dto),
            providerIDs: dto.ProviderIds ?? [:],
            artworkSelections: Self.heroArtworkSelections(for: dto, client: client),
            locallyValidatedPlayableSource: dto.LocationType?.caseInsensitiveCompare("Virtual") != .orderedSame
                && !(self.kind == .jellyfin && dto.isUnavailableCatalogEpisode),
            mediaInfo: Self.sourceMetadata(
                container: dto.MediaSources?.first?.Container,
                streams: dto.MediaStreams ?? dto.MediaSources?.first?.MediaStreams ?? [],
                sourceRevision: dto.MediaSources?.first.map {
                    Self.sourceRevision(itemID: dto.Id, source: $0)
                },
                fileSizeBytes: dto.MediaSources?.first.flatMap { Self.fileSizeBytes(for: $0) },
                fileName: dto.MediaSources?.first?.Path.flatMap(Self.fileName(fromPath:)),
                declaredAudioLanguages: Self.declaredAudioLanguages(for: dto.MediaSources?.first)
            ) ?? Self.dimensionMetadata(for: dto),
            versions: Self.versions(
                from: dto.MediaSources,
                defaultStreams: dto.MediaStreams
            ),
            isFavorite: dto.UserData?.IsFavorite ?? false,
            lastPlayedAt: Self.parseDate(dto.UserData?.LastPlayedDate),
            librarySortValues: LibrarySortValues(
                sortName: dto.SortName, dateAdded: Self.parseDate(dto.DateCreated),
                audienceRating: dto.CommunityRating.map { $0 * 10 },
                criticRating: dto.CriticRating, playCount: dto.UserData?.PlayCount ?? 0,
                watched: dto.UserData?.Played ?? false
            )
        )
        return projectingWatchHistory(item)
    }

    private static func dimensionMetadata(for dto: BaseItemDto) -> MediaSourceMetadata? {
        guard dto.Width != nil || dto.Height != nil else { return nil }
        return MediaSourceMetadata(video: .init(width: dto.Width, height: dto.Height))
    }

    private static func technicalSourceSummary(_ sources: [MediaSourceInfo]?) -> String {
        guard let sources, !sources.isEmpty else { return "none" }
        return sources.enumerated().map { index, source in
            "\(index){container=\(source.Container ?? "-");streams=["
                + technicalStreamSummary(source.MediaStreams) + "]}"
        }.joined(separator: ",")
    }

    private static func technicalStreamSummary(_ streams: [MediaStreamDto]?) -> String {
        guard let streams, !streams.isEmpty else { return "none" }
        return streams.map { stream in
            [
                "type=\(stream.`Type`)",
                "codec=\(stream.Codec ?? "-")",
                "profile=\(stream.Profile ?? "-")",
                "title=\(stream.DisplayTitle ?? "-")",
                "size=\(stream.Width.map(String.init) ?? "-")x\(stream.Height.map(String.init) ?? "-")",
                "range=\(stream.VideoRange ?? "-")",
                "rangeType=\(stream.VideoRangeType ?? "-")",
                "extended=\(stream.ExtendedVideoType ?? "-")",
                "subtype=\(stream.ExtendedVideoSubType ?? "-")",
                "transfer=\(stream.ColorTransfer ?? "-")",
                "layout=\(stream.ChannelLayout ?? "-")",
                "default=\(stream.IsDefault.map(String.init) ?? "-")"
            ].joined(separator: ";")
        }.joined(separator: "|")
    }

    /// Maps a detail item's `MediaSources` into provider-agnostic
    /// `MediaVersion`s, deriving each version's resolution / HDR / audio facts
    /// from its primary video and audio streams. Returns `[]` for items fetched
    /// without source info (rows/cards) or with a single source, so the picker
    /// only appears when there's a genuine choice. The server's first source is
    /// flagged `isDefault`.
    static func versions(
        from sources: [MediaSourceInfo]?,
        defaultStreams: [MediaStreamDto]? = nil
    ) -> [MediaVersion] {
        guard let sources, sources.count > 1 else { return [] }
        return sources.enumerated().map { index, source in
            // Emby's item-level `MediaStreams` is the authoritative metadata for
            // the primary/default source; its nested source stream can be trimmed
            // and omit ExtendedVideoType, which made a Dolby Vision version read
            // as SDR in the detail hero. Non-default versions remain source-local.
            let streams = index == 0 && !(defaultStreams ?? []).isEmpty
                ? defaultStreams ?? []
                : source.MediaStreams ?? []
            let video = streams.first { $0.`Type` == "Video" }
            let audio = streams.first { $0.`Type` == "Audio" && $0.IsDefault == true }
                ?? streams.first { $0.`Type` == "Audio" }
            let fileName = source.Path.flatMap(Self.fileName(fromPath:))
            let sizeBytes = Self.fileSizeBytes(for: source)
            return MediaVersion(
                id: source.Id ?? "\(index)",
                name: source.Name,
                fileName: fileName,
                width: video?.Width,
                height: video?.Height,
                bitrate: source.Bitrate ?? video?.BitRate,
                sizeBytes: sizeBytes,
                duration: source.RunTimeTicks.map { TimeInterval($0) / 10_000_000 },
                isDefault: index == 0,
                videoCodec: video?.Codec,
                videoRange: video.flatMap(Self.normalizedVideoRangeType(for:))
                    ?? video?.VideoRange,
                audioCodec: audio?.Codec,
                audioChannels: audio?.Channels,
                audioProfile: audio?.Profile,
                container: source.Container,
                sourceMetadata: Self.sourceMetadata(
                    container: source.Container,
                    streams: streams,
                    fileSizeBytes: sizeBytes,
                    fileName: fileName,
                    declaredAudioLanguages: Self.declaredAudioLanguages(for: source)
                )
            )
        }
    }

    private static func fileName(fromPath path: String) -> String? {
        MediaSourceDisplayName.fileName(from: path)
    }

    private static func declaredAudioLanguages(for source: MediaSourceInfo?) -> [String] {
        guard let source, source.IsRemote == true else { return [] }
        return MediaSourceDisplayName.declaredAudioLanguages(from: source.Name)
    }

    static func fileSizeBytes(for source: MediaSourceInfo) -> Int64? {
        guard source.IsRemote == true,
              let declared = MediaSourceDisplayName.declaredFileSizeBytes(from: source.Name) else {
            return source.Size
        }
        if source.Size != declared {
            PlozzLog.networking.info(
                "Remote source uses explicitly labeled file size: declaredBytes=\(declared) structuredBytes=\(source.Size ?? 0)"
            )
        }
        return declared
    }

    private static func sourceRevision(
        itemID: String,
        source: MediaSourceInfo
    ) -> String {
        MediaBrowserProbeDescriptorStore.revision(
            itemID: itemID,
            sourceID: source.Id ?? itemID,
            etag: source.ETag,
            size: source.Size
        )
    }

    private static let iso8601Fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso8601Plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// Parses a Jellyfin ISO-8601 timestamp (e.g. `LastPlayedDate`). Jellyfin
    /// emits .NET-style 7-digit fractional seconds. Preserve millisecond
    /// precision without running a regular expression for each library item.
    static func parseDate(_ raw: String?) -> Date? {
        guard var value = raw, !value.isEmpty else { return nil }
        if let dot = value.firstIndex(of: ".") {
            let fraction = value[value.index(after: dot)...].prefix { $0.isNumber }
            if fraction.count > 3 {
                value.removeSubrange(fraction.dropFirst(3).startIndex..<fraction.endIndex)
            }
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) { return date }
        } else if let date = try? Date.ISO8601FormatStyle().parse(value) {
            return date
        }
        return iso8601Fractional.date(from: value) ?? iso8601Plain.date(from: value)
    }

    /// Recovers a leaf's runtime from its own progress when the server omitted it.
    ///
    /// Only for items that report an actual playback position: that is what makes
    /// the arithmetic exact rather than a guess, and it is also what keeps
    /// containers out — a series' percentage counts watched episodes and carries
    /// no position, so it infers nothing and correctly keeps no runtime.
    ///
    /// Bounded on both sides because dividing by a small fraction magnifies the
    /// rounding in whatever the server rounded first, and a wildly wrong runtime
    /// is worse than an absent one: a card that omits the duration looks
    /// incomplete, but a card claiming "14h left" looks broken.
    static func runtimeInferredFromProgress(
        position: TimeInterval?,
        fraction: Double?
    ) -> TimeInterval? {
        guard let position, position > 0,
              let fraction, fraction >= 0.01, fraction < 1
        else { return nil }
        let inferred = position / fraction
        guard inferred >= 30, inferred <= 24 * 60 * 60 else { return nil }
        return inferred
    }


    /// billing order. A headshot URL is built only when the person advertises a
    /// `PrimaryImageTag`, so we never point an avatar at a guaranteed 404.
    /// Entries without a usable id/name are dropped.
    private static func people(from dto: BaseItemDto, client: JellyfinClient) -> [MediaPerson] {
        guard let people = dto.People else { return [] }
        return people.compactMap { person in
            guard let id = person.Id, let name = person.Name, !name.isEmpty else { return nil }
            let imageURL = person.PrimaryImageTag != nil
                ? client.imageURL(itemID: id, kind: .primary, maxWidth: 300, tag: person.PrimaryImageTag)
                : nil
            return MediaPerson(
                id: id,
                name: name,
                role: person.Role.flatMap { $0.isEmpty ? nil : $0 },
                kind: person.`Type`,
                imageURL: imageURL
            )
        }
    }

    /// This title's wide artwork, ranked and split between the two hero screens.
    ///
    /// `BackdropImageTags` is an array — most movies and series carry several — but
    /// every URL this provider built pointed at index 0, so Home and the detail page
    /// drew the identical picture. Note that a *listing* asks the server for one tag
    /// per image type (`ImageTypeLimit=1`, which keeps a grid's payload small), so a
    /// card-level item legitimately has a pool of one; the single-item detail fetch
    /// raises the limit and is where the second picture actually comes from.
    ///
    /// Movie and series Thumb images are landscape cards, not alternate backdrops.
    ///
    /// Ranking and the home/detail split are ``HeroArtworkPlanner``'s, shared with
    /// Plex and the share so a title behaves the same way on every backend.
    private static func heroArtworkSelections(
        for dto: BaseItemDto,
        client: JellyfinClient
    ) -> [ArtworkSelection] {
        let landscape: [ArtworkSelection]
        if dto.Type == "Movie" || dto.Type == "Series",
           let thumb = imageURL(for: dto, kind: .thumb, maxWidth: 3840, client: client) {
            landscape = [.init(placement: .landscapeCard, references: [.remote(thumb)])]
        } else {
            landscape = []
        }
        var candidates: [HeroArtworkCandidate] = []
        for (index, tag) in (dto.BackdropImageTags ?? []).enumerated() {
            guard let url = client.imageURL(
                itemID: dto.Id,
                kind: .backdrop,
                maxWidth: 3840,
                tag: tag,
                index: index
            ) else { continue }
            candidates.append(
                HeroArtworkCandidate(
                    reference: .remote(url),
                    origin: .server,
                    // Nothing has looked at the pixels, and the server does not say.
                    text: .unknown,
                    // The server's own order is its preference, so keep it.
                    score: -Double(index)
                )
            )
        }
        if landscape.isEmpty, let thumb = dto.ImageTags?["Thumb"],
           let url = client.imageURL(itemID: dto.Id, kind: .thumb, maxWidth: 3840, tag: thumb) {
            candidates.append(
                HeroArtworkCandidate(reference: .remote(url), origin: .server, text: .unknown, score: -1000)
            )
        }
        // One picture is not a choice — say nothing and leave both heroes on the
        // legacy ladder they already resolve, rather than restating it as an
        // explicit selection.
        guard candidates.count >= 2 else {
            HeroArtDiagnostics.emitOnce(stage: "jf-pool", key: dto.Id) {
                "jellyfin pool=\(candidates.count) backdropTags=\((dto.BackdropImageTags ?? []).count) "
                + "thumb=\(dto.ImageTags?["Thumb"] != nil) title=\(dto.Name ?? "?") — NO SELECTION"
            }
            return landscape
        }
        HeroArtDiagnostics.emitOnce(stage: "jf-pool", key: dto.Id) {
            "jellyfin pool=\(candidates.count) backdropTags=\((dto.BackdropImageTags ?? []).count) "
            + "thumb=\(dto.ImageTags?["Thumb"] != nil) title=\(dto.Name ?? "?")"
        }
        return HeroArtworkPlanner.selections(for: candidates) + landscape
    }

    /// Builds an *item-owned* image URL only when the DTO actually advertises
    /// that image, so a missing server image yields `nil` (letting the artwork
    /// fallback chain run) instead of a URL that 404s into a blank card. The
    /// item's own `Primary`/`Thumb`/`Logo` live in `ImageTags`; backdrops live in
    /// `BackdropImageTags`. Series-level art (seriesPoster/fallback) is resolved
    /// separately against `SeriesId` and intentionally not gated here.
    private static func imageURL(for dto: BaseItemDto, kind: ImageKind, maxWidth: Int, client: JellyfinClient) -> URL? {
        let tag: String?
        switch kind {
        case .primary: tag = dto.ImageTags?["Primary"]
        case .thumb: tag = dto.ImageTags?["Thumb"]
        case .logo: tag = dto.ImageTags?["Logo"]
        case .backdrop: tag = dto.BackdropImageTags?.first
        }
        guard tag != nil else { return nil }
        return client.imageURL(itemID: dto.Id, kind: kind, maxWidth: maxWidth, tag: tag)
    }

    /// Resolves the stylized title/logo art URL for the detail hero.
    ///
    /// For a series or movie we point at the item's own `Logo` image, but only
    /// when it actually advertises one (`ImageTags["Logo"]`), avoiding a
    /// guaranteed 404. For an episode or season the logo belongs to the owning
    /// series. Keep the unversioned fallback when the feed omits its revision.
    private static func logoURL(for dto: BaseItemDto, client: JellyfinClient) -> URL? {
        switch kind(forItemType: dto.`Type`) {
        case .episode, .season:
            return dto.SeriesId.flatMap { seriesID in
                let tag = dto.ParentLogoItemId == seriesID ? dto.ParentLogoImageTag : nil
                return client.imageURL(itemID: seriesID, kind: .logo, maxWidth: 720, tag: tag)
            }
        default:
            guard let logoTag = dto.ImageTags?["Logo"] else { return nil }
            return client.imageURL(itemID: dto.Id, kind: .logo, maxWidth: 720, tag: logoTag)
        }
    }

    /// Maps Jellyfin's native rating fields onto provider-agnostic ratings.
    ///
    /// `CommunityRating` genuinely has no knowable source. Two providers write it
    /// — TMDb (`vote_average`) and OMDb (IMDb's user score) — and which one wins
    /// is decided by the library's fetcher order, which only an admin can read.
    /// So it stays an unattributed community score.
    ///
    /// `CriticRating` is different, and attributable. Exactly one provider in the
    /// Jellyfin source writes it, and it takes the entry whose source is literally
    /// `"Rotten Tomatoes"` from OMDb — the Tomatometer, never the audience score
    /// (OMDb carries no audience figure at all, which is also why Jellyfin can
    /// never produce a popcorn rating). The only other writer is a local NFO file.
    private static func ratings(from dto: BaseItemDto) -> [ExternalRating] {
        var ratings: [ExternalRating] = []
        if let community = dto.CommunityRating {
            ratings.append(ExternalRating(source: .community, value: community, scale: .outOfTen))
        }
        if let critic = dto.CriticRating {
            // `.percent`, not `.outOfHundred` — the Tomatometer is a percentage of
            // positive reviews ("86%"), not a score out of 100 ("86/100"). Matches
            // how the same score renders when it arrives via our own OMDb call.
            ratings.append(
                ExternalRating(source: .rottenTomatoes, value: critic, scale: .percent)
            )
        }
        return ratings
    }

    func map(stream dto: MediaStreamDto) -> MediaTrack {
        let isSubtitle = dto.`Type` == "Subtitle"
        let title = dto.DisplayTitle ?? dto.Language ?? dto.Codec ?? "Track \(dto.Index)"
        return MediaTrack(
            id: dto.Index,
            kind: isSubtitle ? .subtitle : .audio,
            displayTitle: TrackLabeling.trackDisplayTitle(title, sourceTitles: [dto.Title]),
            sourceTitle: dto.Title,
            language: dto.Language,
            codec: dto.Codec,
            profile: isSubtitle ? nil : MediaSourceMetadata.audioProfile(
                dto.Profile, displayTitles: [dto.DisplayTitle, dto.Title]
            ),
            isDefault: dto.IsDefault ?? false,
            isForced: dto.IsForced ?? false,
            channels: isSubtitle ? nil : dto.Channels,
            isHearingImpaired: dto.IsHearingImpaired == true
                || TrackLabeling.isHearingImpaired(dto.Title)
                || TrackLabeling.isHearingImpaired(dto.DisplayTitle),
            isImageBasedSubtitle: isSubtitle
                && !(dto.IsTextSubtitleStream ?? isTextSubtitleCodec(dto.Codec)),
            isExternal: isSubtitle && dto.IsExternal == true
        )
    }

    /// Maps a subtitle stream, attaching a delivery source for text-based
    /// subtitles so the player can inject them into the native picker even on
    /// direct play. Image-based subs (PGS/VOBSUB) get no text delivery source;
    /// their engine-decoded bitmap cues keep their authored placement.
    func map(
        subtitleStream dto: MediaStreamDto,
        itemID: String,
        sourceID: String
    ) throws -> MediaTrack {
        let isText = dto.IsTextSubtitleStream ?? isTextSubtitleCodec(dto.Codec)
        let deliverySource = isText
            ? try subtitleDeliverySource(
                itemID: itemID,
                sourceID: sourceID,
                streamIndex: dto.Index,
                codec: dto.Codec
            )
            : nil
        return MediaTrack(
            id: dto.Index,
            kind: .subtitle,
            displayTitle: TrackLabeling.trackDisplayTitle(
                dto.DisplayTitle ?? dto.Language ?? dto.Codec ?? "Track \(dto.Index)", sourceTitles: [dto.Title]
            ),
            sourceTitle: dto.Title,
            language: dto.Language,
            codec: dto.Codec,
            isDefault: dto.IsDefault ?? false,
            isForced: dto.IsForced ?? false,
            isHearingImpaired: dto.IsHearingImpaired == true
                || TrackLabeling.isHearingImpaired(dto.Title)
                || TrackLabeling.isHearingImpaired(dto.DisplayTitle),
            deliverySource: deliverySource,
            isImageBasedSubtitle: !isText,
            isExternal: dto.IsExternal ?? false
        )
    }

    /// Fallback text-subtitle detection when the server omits
    /// `IsTextSubtitleStream`, based on the codec token.
    private func isTextSubtitleCodec(_ codec: String?) -> Bool {
        guard let codec = codec?.lowercased() else { return false }
        return ["subrip", "srt", "ass", "ssa", "webvtt", "vtt", "mov_text", "text", "ttml", "subviewer", "sami", "smi"].contains(codec)
    }

    /// Keep SubRip as SRT: Jellyfin's WebVTT conversion adds `line:90%` even to
    /// plain dialogue, which falsely makes it source-positioned in our renderer.
    /// Other text formats retain the existing WebVTT conversion.
    private func subtitleDeliverySource(
        itemID: String,
        sourceID: String,
        streamIndex: Int,
        codec: String?
    ) throws -> SubtitleDeliverySource {
        let format = ["srt", "subrip"].contains(codec?.lowercased() ?? "") ? "srt" : "vtt"
        var pathComponents = URLComponents()
        pathComponents.path =
            "/Videos/\(itemID)/\(sourceID)/Subtitles/\(streamIndex)/0/Stream.\(format)"
        let resource = try AuthenticatedHTTPResource(
            pathBase: .configuredBaseURL,
            path: String(
                pathComponents.percentEncodedPath.drop(while: { $0 == "/" })
            )
        )
        return .authenticatedHTTP(
            try AuthenticatedHTTPPlaybackLocator(
                provider: kind,
                accountID: accountID,
                credentialRevision: credentialRevision,
                itemID: itemID,
                mediaSourceID: sourceID,
                deliveryMode: .directFile,
                formatHint: MediaFormatHint(container: format),
                purpose: .subtitle,
                resource: resource
            )
        )
    }

    private func map(remoteSubtitle dto: RemoteSubtitleInfoDto) -> RemoteSubtitle {
        // Jellyfin's RemoteSubtitleInfo has no explicit SDH flag, so infer it from
        // the subtitle name (word-boundary "SDH"/"HI"/"CC"/…) to feed the SDH
        // accessibility preference client-side.
        let name = dto.Name ?? dto.ProviderName ?? "Subtitle"
        return RemoteSubtitle(
            id: dto.Id ?? "",
            name: name,
            providerName: dto.ProviderName,
            language: dto.ThreeLetterISOLanguageName,
            format: dto.Format,
            communityRating: dto.CommunityRating,
            downloadCount: dto.DownloadCount,
            isForced: dto.IsForced ?? false,
            isHearingImpaired: RemoteSubtitle.nameSuggestsHearingImpaired(name),
            isHashMatch: dto.IsHashMatch == true
        )
    }

    static func kind(forItemType type: String?) -> MediaItemKind {
        switch type {
        case "Movie": return .movie
        case "Series": return .series
        case "Season": return .season
        case "Episode": return .episode
        case "Video", "Trailer", "Audio": return .video
        case "CollectionFolder", "Folder": return .folder
        case "BoxSet": return .collection
        case "Playlist": return .playlist
        default: return .unknown
        }
    }

    private func libraryKind(for view: BaseItemDto) -> MediaItemKind {
        switch view.CollectionType?.lowercased() {
        case "movies": return .movie
        case "tvshows": return .series
        case "boxsets": return .collection
        case nil, "", "mixed":
            return kind == .emby && view.Type == "CollectionFolder" ? .mixedLibrary : .folder
        default: return .folder
        }
    }
}

extension JellyfinProvider: SupplementalStreamFactsProviding {
    public func supplementalStreamFacts(for item: MediaItem) async -> ProbedStreamFacts? {
        guard kind == .emby else { return nil }
        let requirements = SupplementalStreamProbeRequirements.missingEmbyFacts(in: item.mediaInfo)
        guard !requirements.isEmpty, !Task.isCancelled else { return nil }
        guard let authenticatedStreamProber else { return nil }

        var descriptor = await probeDescriptors.descriptor(for: item.id)
        if descriptor == nil,
           let dto = try? await client.item(userID: session.userID, id: item.id) {
            await probeDescriptors.remember(itemID: item.id, sources: dto.MediaSources)
            descriptor = await probeDescriptors.descriptor(for: item.id)
        }
        guard let descriptor else { return nil }
        guard item.selectedVersionID == nil || item.selectedVersionID == descriptor.sourceID else { return nil }
        guard item.mediaInfo?.sourceRevision == nil
                || item.mediaInfo?.sourceRevision == descriptor.revision else { return nil }

        let cached = await probeDescriptors.cachedResult(for: descriptor.revision, requirements: requirements)
        if cached.completed { return Self.supplementalConfirmations(cached.facts, for: item) }

        var queryItems = [
            try? AuthenticatedHTTPQueryItem(name: "static", value: "true"),
            try? AuthenticatedHTTPQueryItem(
                name: "mediaSourceId",
                value: descriptor.sourceID
            )
        ].compactMap { $0 }
        if let etag = descriptor.etag,
           let tag = try? AuthenticatedHTTPQueryItem(name: "tag", value: etag) {
            queryItems.append(tag)
        }
        guard let resource = try? AuthenticatedHTTPResource(
            pathBase: .configuredBaseURL,
            path: "Videos/\(descriptor.itemID)/stream.\(descriptor.container)",
            queryItems: queryItems
        ), let locator = try? AuthenticatedHTTPPlaybackLocator(
            provider: kind,
            accountID: accountID,
            credentialRevision: credentialRevision,
            itemID: descriptor.itemID,
            mediaSourceID: descriptor.sourceID,
            deliveryMode: .directFile,
            formatHint: MediaFormatHint(container: descriptor.container),
            purpose: .originalFile,
            resource: resource
        ) else { return nil }

        let facts = await authenticatedStreamProber.probe(locator: locator, requirements: requirements)
        guard !Task.isCancelled,
              await probeDescriptors.descriptor(for: item.id)?.revision == descriptor.revision else { return nil }
        await probeDescriptors.store(facts, for: descriptor.revision, requirements: requirements)
        let stored = await probeDescriptors.cachedResult(for: descriptor.revision).facts
        return Self.supplementalConfirmations(stored, for: item)
    }

    private static func supplementalConfirmations(_ facts: ProbedStreamFacts?, for item: MediaItem) -> ProbedStreamFacts? {
        guard var facts else { return nil }
        if SourceDynamicRange.providerHint(from: item.mediaInfo) == .dolbyVision,
           SourceDynamicRange.classify(videoRangeType: facts.videoRangeType) != .dolbyVision {
            facts.videoRangeType = nil
        }
        return facts.audioIsAtmos || facts.videoRangeType != nil
            || facts.carriesHDR10PlusMetadata == true ? facts : nil
    }
}

// MARK: - Watched state

extension JellyfinProvider: WatchStateProviding {
    public func setPlayed(_ played: Bool, itemID: String) async throws {
        try await client.setItemPlayed(played, userID: session.userID, itemID: itemID)
    }

    public func setPlayed(_ played: Bool, itemID: String, kind: MediaItemKind?, capturedAt: Date) async throws {
        guard let kind, kind == .season || kind == .series else {
            try await setPlayed(played, itemID: itemID)
            return
        }
        let before = try await client.watchStateEpisodes(userID: session.userID, parentID: itemID, kind: kind)
        try Task.checkCancellation()
        try await WatchMutationDeliveryAuthorization.check()
        try await setPlayed(played, itemID: itemID)

        // A container/list summary can reflect the parent's new flag while the
        // individual episode is unchanged. Confirm each leaf independently.
        for episode in before {
            let state = try await client.episodeWatchState(
                userID: session.userID, itemID: episode.Id, parentID: itemID, kind: kind
            )
            if state.Played == played, (state.PlaybackPositionTicks ?? 0) <= 0 { continue }
            try Task.checkCancellation()
            try await WatchMutationDeliveryAuthorization.check()
            if state.Played != played {
                try await setPlayed(played, itemID: episode.Id)
            }
            try Task.checkCancellation()
            try await WatchMutationDeliveryAuthorization.check()
            try await setResumePosition(0, itemID: episode.Id, capturedAt: capturedAt)
            let verified = try await client.episodeWatchState(
                userID: session.userID, itemID: episode.Id, parentID: itemID, kind: kind
            )
            guard verified.Played == played, (verified.PlaybackPositionTicks ?? 0) <= 0 else {
                throw AppError.invalidResponse
            }
        }
    }
}

extension JellyfinProvider: ContinueWatchingRemovable, ResumeStateWriting {
    public func removeFromContinueWatching(itemID: String) async throws {
        if kind == .emby {
            try await client.hideFromResume(userID: session.userID, itemID: itemID)
            return
        }
        let item = try await client.item(userID: session.userID, id: itemID)
        guard item.Id == itemID, let state = item.UserData else { throw AppError.invalidResponse }
        let lastPlay = Self.parseDate(state.LastPlayedDate)
        let stamp = Date()
        if item.Type == "Episode" {
            guard let homeDismissals else { throw DurableLocalStateError.storageUnavailable }
            try await WatchMutationDeliveryAuthorization.check()
            try homeDismissals.hide(itemID, asOf: max(stamp, lastPlay ?? .distantPast))
        }
        if (state.PlaybackPositionTicks ?? 0) > 0 {
            try await WatchMutationDeliveryAuthorization.check()
            try await setResumePosition(0, itemID: itemID, capturedAt: lastPlay ?? stamp)
        }
    }

    /// Writes a resume position **out-of-band** (convergence/durability path)
    /// without disturbing any live now-playing session.
    ///
    /// Routes through the session-less user-data endpoint
    /// (`POST /UserItems/{itemId}/UserData`, Jellyfin 10.9+), updating position
    /// and recency while preserving watched state. The previous implementation reported a `stop` at
    /// the position, which posts to `/Sessions/Playing/Stopped` and **terminates
    /// the live session**, snapping the server's now-playing dashboard to 0:00 —
    /// the bug this avoids. A position of `0` clears the resume point.
    ///
    /// On Jellyfin < 10.9 (no user-data endpoint → `404`) it falls back to the
    /// legacy stop report so the position still converges rather than being
    /// silently dropped (durability / never-drop). Documented caveat: on that
    /// older-server fallback only, a convergence write can still disturb a
    /// concurrent live session of the same title.
    ///
    /// Emby's user-scoped endpoint resets an omitted Played flag, so the client
    /// reads and preserves it explicitly. A failed read or write must throw so
    /// the outbox retries, never synthesize a stop that could terminate another
    /// transcode on that device.
    public func setResumePosition(_ seconds: TimeInterval, itemID: String, capturedAt: Date = Date()) async throws {
        do {
            try await client.updatePlaybackPosition(max(seconds, 0), userID: session.userID, itemID: itemID, lastPlayedAt: capturedAt)
        } catch AppError.notFound where kind == .jellyfin {
            let progress = PlaybackProgress(
                itemID: itemID,
                playSessionID: nil,
                positionSeconds: max(seconds, 0),
                isPaused: true
            )
            try await reportPlayback(progress, event: .stop, origin: "resume-convergence-fallback")
        }
    }
}

// MARK: - Watchlist (Favorites)

extension JellyfinProvider: WatchlistProviding {
    /// Jellyfin has no separate "watchlist"; its first-class equivalent is the
    /// per-user Favorites flag, which is exactly the unified Watchlist semantics
    /// we want (a title the user marked to find again). Writes go to
    /// `/Users/{uid}/FavoriteItems/{id}`.
    public func setWatchlisted(_ on: Bool, item: MediaItem) async throws {
        try await client.setFavorite(on, userID: session.userID, itemID: item.id)
    }

    /// Returns the user's favourited movies & series as the Watchlist row.
    /// Episodes are intentionally excluded so the row stays title-level.
    public func watchlist() async throws -> [MediaItem] {
        try await mapCards(client.favorites(userID: session.userID))
    }
}

// MARK: - Metadata refresh

extension JellyfinProvider: MetadataRefreshing {
    /// Triggers a full server-side metadata + image refresh for the item,
    /// replacing existing fields so corrected names/artwork propagate. Fire and
    /// forget: the server processes it asynchronously.
    public func refreshMetadata(itemID: String) async throws {
        try await client.refreshMetadata(itemID: itemID)
    }
}

import Foundation

public protocol PlaybackInventoryPreparing: MediaProvider {
    var accountID: String { get }
    var credentialRevision: CredentialRevision { get }
    @discardableResult
    func preparePlaybackInventory(id: String, kind: MediaItemKind) async throws -> PreparedPlaybackInventory?
}

public struct PreparedPlaybackInventory: Sendable {
    public let versions: [MediaVersion]
    public let defaultSourceID: String
    private let originalFile: @Sendable (String) -> AuthenticatedHTTPPlaybackLocator?

    public init(
        versions: [MediaVersion], defaultSourceID: String,
        originalFile: @escaping @Sendable (String) -> AuthenticatedHTTPPlaybackLocator?
    ) {
        self.versions = versions
        self.defaultSourceID = defaultSourceID
        self.originalFile = originalFile
    }

    public func originalFileLocator(for mediaSourceID: String) -> AuthenticatedHTTPPlaybackLocator? {
        originalFile(mediaSourceID)
    }
}

public protocol MediaProvider: Sendable {
    var kind: ProviderKind { get }

    var session: UserSession { get }

    var trackerWatchHistory: TrackerWatchHistory? { get }

    var catalogIdentityRequiresEnrichment: Bool { get }

    var catalogResumeRequiresEnrichment: Bool { get }

    func catalogListingFingerprint() async -> String?

    func resetCatalogIdentityDetails() async

    var hasActiveLiveStream: Bool { get async }

    var playbackInventoryRequiresEnrichment: Bool { get }

    // MARK: Library browsing

    var sharesLibraryInventoryAcrossProfiles: Bool { get }

    func libraries() async throws -> [MediaLibrary]

    /// Int.max requests the complete feed. Page in bounded batches rather than sending that
    /// value as a server limit.
    func continueWatching(limit: Int) async throws -> [MediaItem]

    func continueWatching(limit: Int, includeSeriesRecency: Bool) async throws -> [MediaItem]

    func latest(limit: Int) async throws -> [MediaItem]

    func homeRowPage(_ feed: HomeRowFeed, startIndex: Int, limit: Int) async throws -> HomeRowPage

    func libraryRecentlyAddedPage(in libraryID: String, kind: MediaItemKind, startIndex: Int, limit: Int) async throws -> HomeRowPage

    func continueWatching(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem]

    func contains(_ item: MediaItem, inLibrary libraryID: String) -> Bool

    func latest(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem]

    func recentlyAddedWatchState(_ items: [MediaItem]) async throws -> [MediaItem]

    func item(id: String) async throws -> MediaItem

    func trackerHistoryItem(id: String) async throws -> MediaItem

    /// This lookup can trigger server probing. Throw if discovery fails because a placeholder
    /// can bypass the version picker.
    func playbackItem(id: String) async throws -> MediaItem

    func externalMediaLink(for itemID: String, mediaSourceID: String?) async throws -> ExternalMediaLink

    func trailers(for itemID: String) async throws -> [MediaItem]

    func cinemaTrailers(for itemID: String) async throws -> [MediaItem]

    func cinemaFeatureLibraryID(for itemID: String) async throws -> String?

    func cinemaPreviews(for item: MediaItem, trailerCount: Int, requiresLibraryID: Bool) async throws -> [CinemaPreview]

    /// playback path as its parent. Hosted/licensed online clips are excluded;
    func extras(for itemID: String) async throws -> [MediaExtra]

    func themeMusic(for itemID: String) async throws -> ThemeMusic?

    func children(of itemID: String) async throws -> [MediaItem]

    func episodes(inSeason seasonID: String, ofSeries seriesID: String) async throws -> [MediaItem]

    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage

    func collections(in libraryID: String, page: PageRequest) async throws -> MediaPage

    func collections(
        in libraryID: String, page: PageRequest,
        progress: @escaping @Sendable (LibraryCollectionProgress) async -> Void
    ) async throws -> MediaPage

    func personalCollections(page: PageRequest) async throws -> MediaPage

    func collectionMembers(of collectionID: String, page: PageRequest) async throws -> MediaPage

    func videoPlaylists(in libraryID: String, page: PageRequest) async throws -> MediaPage

    func videoPlaylistMembers(of playlistID: String, page: PageRequest) async throws -> MediaPage

    func letterIndex(in containerID: String, kind: MediaItemKind, sort: SortDescriptor) async throws -> [LibraryLetterIndexEntry]
    func letterPosition(in containerID: String, kind: MediaItemKind, letter: String,
                        sort: SortDescriptor) async throws -> Int?

    func libraryHubs(libraryID: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection]

    func homeHubs(
        libraryID: String, kind: MediaItemKind, limit: Int, includeUnpromoted: Bool
    ) async throws -> [LibrarySection]

    func homeContinueWatching(
        limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool
    ) async throws -> [MediaItem]

    func homeNextUp(libraryID: String, limit: Int) async throws -> [MediaItem]

    func serverHomeLayout() async throws -> ServerHomeLayout?

    func serverHomeItems(
        section: ServerHomeSection, limit: Int, excludingLibraryIDs: Set<String>
    ) async throws -> [MediaItem]

    func serverHomeItems(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<[MediaItem], AppError>]

    func serverHomeContent(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<ServerHomeRowContent, AppError>]

    // MARK: Search

    func search(query: String, limit: Int) async throws -> [MediaItem]

    var searchesOnDevice: Bool { get }

    func search(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> [MediaItem]

    func searchIncludingCredits(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> MediaSearchPage

    // MARK: Playback

    func playbackInfo(for itemID: String) async throws -> PlaybackRequest

    func playbackInfo(for itemID: String, forceTranscode: Bool) async throws -> PlaybackRequest

    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest

    func playbackPreparationLocator(
        for itemID: String, mediaSourceID: String
    ) async throws -> NetworkFileLocator?

    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws

    // MARK: Subtitles

    func remoteSubtitleSearch(itemID: String, language: String, preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle]

    func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws

    func subtitleTracks(forItemID itemID: String) async throws -> [MediaTrack]

    func remoteSubtitleSearch(context: RemoteSubtitleContext, language: String,
                              preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle]
    func downloadRemoteSubtitle(context: RemoteSubtitleContext, subtitleID: String) async throws -> MediaTrack?
    func subtitleTracks(context: RemoteSubtitleContext) async throws -> [MediaTrack]

    // MARK: Skip segments

    func mediaSegments(for itemID: String) async throws -> [MediaSegment]

    // MARK: Images

    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL?

    func reauthenticatedImageURL(
        _ persistedURL: URL,
        maxWidth: Int?
    ) -> URL?

    /// Validate both origin and provider path before accepting a saved image URL because
    /// callers attach account credentials on success.
    func ownsPersistedImageURL(_ persistedURL: URL) -> Bool

    // MARK: People

    func items(withPerson personID: String, limit: Int) async throws -> [MediaItem]

    func person(id: String) async throws -> MediaPerson?

    func person(externalID: String, name: String) async -> MediaPerson?

    func items(withPersonNamed name: String, limit: Int) async throws -> [MediaItem]

    func person(named name: String) async throws -> MediaPerson?

    // MARK: Connection locality

    /// Plex advertises LAN addresses even to remote clients, so classify the resolved
    /// connection rather than the advertised base URL.
    var connectionLocality: SourceLocality { get }
}

public protocol MediaFileBrowsing: Sendable {
    var fileBrowserLibrary: MediaLibrary { get }
    var rawFileBrowserRootID: String { get }
}

public extension MediaFileBrowsing {
    var rawFileBrowserRootID: String { fileBrowserLibrary.id }
}

public protocol MediaSortFieldProviding: Sendable {
    func supportedSortFields(
        in containerID: String,
        kind: MediaItemKind
    ) -> [SortField]
}

public protocol InteractiveBrowseActivityReporting: Sendable {
    func noteInteractiveBrowseActivity() async
}

// MARK: - Persisted provider URLs

public enum MediaProviderURLIdentity {
    public static func matchingBaseURL(for url: URL, among bases: [URL]) -> URL? {
        bases.filter { relativeResourcePath(of: url, under: $0) != nil }
            .max { $0.path.count < $1.path.count }
    }

    public static func relativeEncodedResourcePath(of url: URL, under baseURL: URL) -> String? {
        guard relativeResourcePath(of: url, under: baseURL) != nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let base = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = base.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let prefix = basePath.isEmpty ? "" : "/" + basePath
        guard components.percentEncodedPath == prefix
            || components.percentEncodedPath.hasPrefix(prefix + "/") else { return nil }
        return String(components.percentEncodedPath.dropFirst(prefix.count).drop(while: { $0 == "/" }))
    }

    public static func relativeResourcePath(
        of url: URL,
        under baseURL: URL
    ) -> String? {
        guard url.user == nil, url.password == nil,
              baseURL.user == nil, baseURL.password == nil,
              let urlScheme = url.scheme,
              let urlHost = url.host,
              let baseScheme = baseURL.scheme,
              let baseHost = baseURL.host,
              Self.hostsMayMatch(urlHost, baseHost),
              let urlOrigin = try? NetworkOrigin(
                  scheme: urlScheme,
                  host: urlHost,
                  port: url.port
              ),
              let baseOrigin = try? NetworkOrigin(
                  scheme: baseScheme,
                  host: baseHost,
                  port: baseURL.port
              ),
              urlOrigin == baseOrigin
        else { return nil }

        var basePath = baseURL.path
        while basePath.count > 1, basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        if basePath == "/" { basePath = "" }

        let path = url.path
        guard path.hasPrefix("/") else { return nil }
        guard !basePath.isEmpty else { return path }
        guard path == basePath || path.hasPrefix(basePath + "/") else {
            return nil
        }
        let relative = String(path.dropFirst(basePath.count))
        return relative.isEmpty ? "/" : relative
    }

    static func hostsMayMatch(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        func bare(_ host: String) -> Substring {
            host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2
                ? host.dropFirst().dropLast()
                : host[...]
        }
        if bare(lhs).lowercased() == bare(rhs).lowercased() { return true }
        func mayTrim(_ host: String) -> Bool {
            host.unicodeScalars.first?.properties.isWhitespace == true
                || host.unicodeScalars.last?.properties.isWhitespace == true
        }
        return mayTrim(lhs) || mayTrim(rhs)
    }

    public static func isPlexArtworkResourcePath(_ path: String) -> Bool {
        path.hasPrefix("/library/metadata/")
            || path.hasPrefix("/library/sections/")
    }

    public static func isJellyfinArtworkResourcePath(_ path: String) -> Bool {
        let segments = path.split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.lowercased() }
        guard segments.count >= 4,
              segments[0] == "items" || segments[0] == "users"
        else { return false }
        return segments[2] == "images"
    }
}

// MARK: - Optional subtitle capability defaults

public extension MediaProvider {
    var trackerWatchHistory: TrackerWatchHistory? { nil }

    func projectingWatchHistory(_ item: MediaItem) -> MediaItem {
        trackerWatchHistory?.project(item) ?? item
    }

    @MainActor package var projectedWatchRevision: UInt64? {
        guard let trackerWatchHistory, trackerWatchHistory.enabled else { return nil }
        return trackerWatchHistory.revision
    }

    func episodes(inSeason seasonID: String, ofSeries seriesID: String) async throws -> [MediaItem] {
        try await children(of: seasonID)
    }

    func trackerHistoryItem(id: String) async throws -> MediaItem {
        try await item(id: id)
    }

    func externalMediaLink(for itemID: String, mediaSourceID: String?) async throws -> ExternalMediaLink {
        throw AppError.unknown("This source does not support external title links.")
    }
    var catalogIdentityRequiresEnrichment: Bool { false }
    var catalogResumeRequiresEnrichment: Bool { false }
    func catalogListingFingerprint() async -> String? { nil }
    func resetCatalogIdentityDetails() async {}
    var hasActiveLiveStream: Bool { get async { false } }
    var playbackInventoryRequiresEnrichment: Bool { false }
    var sharesLibraryInventoryAcrossProfiles: Bool { true }

    func playbackItem(id: String) async throws -> MediaItem {
        try await item(id: id)
    }

    func collections(in libraryID: String, page: PageRequest) async throws -> MediaPage {
        throw AppError.notFound
    }

    func collections(
        in libraryID: String, page: PageRequest,
        progress: @escaping @Sendable (LibraryCollectionProgress) async -> Void
    ) async throws -> MediaPage {
        try await collections(in: libraryID, page: page)
    }

    func personalCollections(page: PageRequest) async throws -> MediaPage {
        throw AppError.notFound
    }

    func collectionMembers(of collectionID: String, page: PageRequest) async throws -> MediaPage {
        guard page.startIndex >= 0, page.limit > 0 else { throw AppError.invalidResponse }
        let members = try await children(of: collectionID)
        return MediaPage(
            items: Array(members.dropFirst(page.startIndex).prefix(page.limit)),
            startIndex: page.startIndex,
            totalCount: members.count
        )
    }

    func videoPlaylists(in libraryID: String, page: PageRequest) async throws -> MediaPage {
        throw AppError.notFound
    }

    func videoPlaylistMembers(of playlistID: String, page: PageRequest) async throws -> MediaPage {
        throw AppError.notFound
    }

    func reauthenticatedImageURL(
        _ persistedURL: URL,
        maxWidth: Int?
    ) -> URL? {
        persistedURL
    }

    func ownsPersistedImageURL(_ persistedURL: URL) -> Bool {
        false
    }

    func letterIndex(in containerID: String, kind: MediaItemKind, sort: SortDescriptor) async throws -> [LibraryLetterIndexEntry] { [] }

    func letterPosition(in containerID: String, kind: MediaItemKind, letter: String,
                        sort: SortDescriptor) async throws -> Int? {
        try await letterIndex(in: containerID, kind: kind, sort: sort)
            .first { $0.letter == letter }?.startIndex
    }

    func libraryHubs(libraryID: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection] { [] }

    func homeHubs(
        libraryID: String, kind: MediaItemKind, limit: Int, includeUnpromoted: Bool
    ) async throws -> [LibrarySection] {
        try await libraryHubs(libraryID: libraryID, kind: kind, limit: limit)
    }

    func homeContinueWatching(
        limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool
    ) async throws -> [MediaItem] {
        try await continueWatching(limit: limit, inLibraries: libraryIDs)
    }

    func continueWatching(limit: Int, includeSeriesRecency: Bool) async throws -> [MediaItem] {
        try await continueWatching(limit: limit)
    }

    func homeNextUp(libraryID: String, limit: Int) async throws -> [MediaItem] { [] }

    func serverHomeLayout() async throws -> ServerHomeLayout? { nil }

    func serverHomeItems(
        section: ServerHomeSection, limit: Int, excludingLibraryIDs: Set<String>
    ) async throws -> [MediaItem] {
        throw AppError.notFound
    }

    func serverHomeItems(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<[MediaItem], AppError>] {
        var results: [String: Result<[MediaItem], AppError>] = [:]
        for section in sections {
            do {
                try Task.checkCancellation()
                results[section.id] = .success(try await serverHomeItems(
                    section: section, limit: limit, excludingLibraryIDs: excludingLibraryIDs
                ))
            } catch is CancellationError {
                results[section.id] = .failure(.cancelled)
            } catch {
                results[section.id] = .failure((error as? AppError) ?? .unknown(""))
            }
        }
        return results
    }

    func serverHomeContent(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<ServerHomeRowContent, AppError>] {
        await serverHomeItems(sections: sections, limit: limit, excludingLibraryIDs: excludingLibraryIDs)
            .mapValues { $0.map { ServerHomeRowContent(items: $0) } }
    }

    func items(withPerson personID: String, limit: Int) async throws -> [MediaItem] { [] }

    func person(id: String) async throws -> MediaPerson? { nil }
    func person(externalID: String, name: String) async -> MediaPerson? { nil }

    func items(withPersonNamed name: String, limit: Int) async throws -> [MediaItem] { [] }

    func person(named name: String) async throws -> MediaPerson? { nil }

    var searchesOnDevice: Bool { false }

    func searchIncludingCredits(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> MediaSearchPage {
        let titles = try await search(query: query, limit: limit, excludingLibraries: disabledLibraryIDs)
        return MediaSearchPage(candidates: titles, query: LibrarySearchQuery(query), limit: limit)
    }

    func search(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> [MediaItem] {
        let hits = try await search(query: query, limit: limit)
        guard !disabledLibraryIDs.isEmpty else { return hits }
        let disabled = Set(disabledLibraryIDs)
        return hits.filter { $0.libraryID.map { !disabled.contains($0) } ?? false }
    }

    func remoteSubtitleSearch(itemID: String, language: String, preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle] { [] }
    func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws {}
    func subtitleTracks(forItemID itemID: String) async throws -> [MediaTrack] { [] }

    func remoteSubtitleSearch(context: RemoteSubtitleContext, language: String,
                              preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle] {
        try await remoteSubtitleSearch(itemID: context.itemID, language: language, preference: preference)
    }

    func downloadRemoteSubtitle(context: RemoteSubtitleContext, subtitleID: String) async throws -> MediaTrack? {
        try await downloadRemoteSubtitle(itemID: context.itemID, subtitleID: subtitleID)
        return nil
    }

    func subtitleTracks(context: RemoteSubtitleContext) async throws -> [MediaTrack] {
        try await subtitleTracks(forItemID: context.itemID)
    }

    func remoteSubtitleSearch(itemID: String, language: String) async throws -> [RemoteSubtitle] {
        try await remoteSubtitleSearch(itemID: itemID, language: language, preference: .default)
    }

    func mediaSegments(for itemID: String) async throws -> [MediaSegment] { [] }

    func continueWatching(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        try await continueWatching(limit: limit)
    }

    func contains(_ item: MediaItem, inLibrary libraryID: String) -> Bool {
        item.libraryID == libraryID
    }

    func latest(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        try await latest(limit: limit)
    }

    func recentlyAddedWatchState(_ items: [MediaItem]) async throws -> [MediaItem] {
        items
    }

    func trailers(for itemID: String) async throws -> [MediaItem] { [] }
    func cinemaTrailers(for itemID: String) async throws -> [MediaItem] {
        try await trailers(for: itemID).filter { !$0.isYouTubeTrailer && !$0.opensExternalSource }
    }
    func cinemaFeatureLibraryID(for itemID: String) async throws -> String? { nil }

    func cinemaPreviews(for item: MediaItem, trailerCount: Int, requiresLibraryID: Bool) async throws -> [CinemaPreview] { [] }

    func cinemaPreviews(for item: MediaItem, trailerCount: Int) async throws -> [CinemaPreview] {
        try await cinemaPreviews(for: item, trailerCount: trailerCount, requiresLibraryID: false)
    }

    func extras(for itemID: String) async throws -> [MediaExtra] { [] }

    func themeMusic(for itemID: String) async throws -> ThemeMusic? { nil }

    func playbackInfo(for itemID: String, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID)
    }

    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID, forceTranscode: forceTranscode)
    }

    func playbackPreparationLocator(
        for itemID: String, mediaSourceID: String
    ) async throws -> NetworkFileLocator? { nil }

    var connectionLocality: SourceLocality {
        SourceLocalityClassifier.classify(url: session.server.baseURL)
    }
}

public enum LibraryCollectionPresentation: Equatable, Sendable {
    case individualItems
    case serverDefault
}

public struct PageRequest: Equatable, Sendable {
    public var startIndex: Int
    public var limit: Int
    public var sort: SortDescriptor
    public var filters: LibraryFilters
    public var collectionPresentation: LibraryCollectionPresentation

    public var allowsServerCollections: Bool {
        collectionPresentation == .serverDefault && sort.field == .name && filters.isEmpty
    }

    package var usesWatchHistory: Bool {
        [.unwatched, .inProgress].contains(filters.filter) || [.progress, .plays, .lastPlayed].contains(sort.field)
    }

    public func usesServerCollections(for kind: MediaItemKind) -> Bool {
        kind == .movie && allowsServerCollections
    }

    public init(
        startIndex: Int = 0,
        limit: Int = PageRequest.defaultLimit,
        sort: SortDescriptor = .default,
        filters: LibraryFilters = .all,
        collectionPresentation: LibraryCollectionPresentation = .individualItems
    ) {
        self.startIndex = startIndex
        self.limit = limit
        self.sort = sort
        self.filters = filters
        self.collectionPresentation = collectionPresentation
    }

    public static let defaultLimit = 60

    public func next() -> PageRequest {
        PageRequest(
            startIndex: startIndex + limit, limit: limit, sort: sort, filters: filters,
            collectionPresentation: collectionPresentation
        )
    }
}

public enum SortField: String, CaseIterable, Codable, Sendable {
    case name
    case dateAdded
    case lastEpisodeDateAdded
    case releaseDate
    case communityRating
    case runtime
    case random
    case year
    case criticRating
    case userRating
    case contentRating
    case progress
    case plays
    case lastPlayed

    public static let legacyFields: [Self] = [
        .name, .dateAdded, .releaseDate, .communityRating, .runtime, .random
    ]

    public var displayName: LocalizedStringResource {
        switch self {
        case .name:
            return LocalizedStringResource("sortField.name", defaultValue: "Name", comment: "Library sort menu option.")
        case .dateAdded:
            return LocalizedStringResource(
                "sortField.dateAdded",
                defaultValue: "Date Added",
                comment: "Library sort menu option."
            )
        case .lastEpisodeDateAdded:
            return LocalizedStringResource(
                "sortField.lastEpisodeDateAdded", defaultValue: "Last Episode Date Added",
                comment: "Sort shows by when an episode was last added to the library, not by air date."
            )
        case .releaseDate:
            return LocalizedStringResource(
                "sortField.releaseDate",
                defaultValue: "Release Date",
                comment: "Library sort menu option."
            )
        case .communityRating:
            return LocalizedStringResource(
                "sortField.audienceRating",
                defaultValue: "Audience Rating",
                comment: "Library sort menu option."
            )
        case .runtime:
            return LocalizedStringResource(
                "sortField.runtime",
                defaultValue: "Runtime",
                comment: "Library sort menu option."
            )
        case .random:
            return LocalizedStringResource(
                "sortField.random",
                defaultValue: "Random",
                comment: "Library sort menu option."
            )
        case .year: return "Year"
        case .criticRating: return "Critic Rating"
        case .userRating: return "Your Rating"
        case .contentRating: return "Content Rating"
        case .progress: return "Progress"
        case .plays: return "Most Played"
        case .lastPlayed: return "Last Watched"
        }
    }

    public var defaultDirection: SortDirection {
        self == .name || self == .contentRating ? .ascending : .descending
    }
}

public enum SortDirection: String, CaseIterable, Codable, Sendable {
    case ascending
    case descending

    public var displayName: LocalizedStringResource {
        switch self {
        case .ascending:
            return LocalizedStringResource(
                "sortDirection.ascending",
                defaultValue: "Ascending",
                comment: "Library sort direction option."
            )
        case .descending:
            return LocalizedStringResource(
                "sortDirection.descending",
                defaultValue: "Descending",
                comment: "Library sort direction option."
            )
        }
    }
}

public struct SortDescriptor: Equatable, Codable, Sendable {
    public var field: SortField
    public var direction: SortDirection

    public init(field: SortField, direction: SortDirection) {
        self.field = field
        self.direction = direction
    }

    public static let `default` = SortDescriptor(field: .name, direction: .ascending)
}

public struct LibraryCollectionProgress: Equatable, Sendable {
    public let items: [MediaItem]
    public let checked: Int
    public let total: Int

    public init(items: [MediaItem], checked: Int, total: Int) {
        self.items = items
        self.checked = checked
        self.total = total
    }
}

public struct MediaPage: Equatable, Sendable {
    public var items: [MediaItem]
    public var startIndex: Int
    public var totalCount: Int

    public init(items: [MediaItem], startIndex: Int, totalCount: Int) {
        self.items = items
        self.startIndex = startIndex
        self.totalCount = totalCount
    }

    public var endIndex: Int { startIndex + items.count }

    public var hasMore: Bool { endIndex < totalCount }
}

public enum PlaybackEvent: String, Sendable {
    case start
    case progress
    case pause
    case unpause
    case stop
}

public enum ImageKind: String, Sendable {
    case primary
    case backdrop
    case thumb
    case logo
}

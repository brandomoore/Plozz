import Foundation

/// A settled detail page may prepare its one Play target. This never starts
/// playback or substitutes for the explicit, viewer-checked playbackItem read.
public protocol PlaybackInventoryPreparing: MediaProvider {
    var accountID: String { get }
    var credentialRevision: CredentialRevision { get }
    /// Nil when nothing current was read, for example because the server was busy.
    @discardableResult
    func preparePlaybackInventory(id: String, kind: MediaItemKind) async throws -> PreparedPlaybackInventory?
}

/// A title's current versions, and where Play would read each original file.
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

    /// Nil when the address Play will use can't be known before it is negotiated.
    public func originalFileLocator(for mediaSourceID: String) -> AuthenticatedHTTPPlaybackLocator? {
        originalFile(mediaSourceID)
    }
}

/// The provider abstraction that lets Plozz support multiple backends.
///
/// Managed servers, IPTV, network shares and music-only Subsonic use this seam.
/// Jellyfin and Emby share `ProviderJellyfin.JellyfinProvider`; Plex, Silo,
/// shares, IPTV and Subsonic have their own adapters. Shared features respect
/// provider capabilities rather than assuming every source has a video library,
/// server-side transcoding or remote watch state.
///
/// All methods are `async` and throw `AppError`. Implementations must:
///  * never log secrets/tokens;
///  * map transport errors onto `AppError`;
///  * be safe to call from the main actor (network work hops off internally).
public protocol MediaProvider: Sendable {
    var kind: ProviderKind { get }

    /// The authenticated session this provider is bound to.
    var session: UserSession { get }

    /// Profile-bound read projection. This does not grant any write capability.
    var trackerWatchHistory: TrackerWatchHistory? { get }

    /// Catalog/search cards may expose one external ID but omit the other
    /// namespaces needed to match a title across providers. Fetch full details
    /// before publishing those cards as complete identity-index/search evidence.
    /// Fresh cards with a complete provider-supplied identity can opt out via
    /// `MediaItem.catalogIdentityIsComplete`; inferred IDs alone cannot.
    var catalogIdentityRequiresEnrichment: Bool { get }

    /// Catalog cards omit resume positions. History discovery must supplement
    /// them with the complete, library-scoped Continue Watching feed.
    var catalogResumeRequiresEnrichment: Bool { get }

    /// Browsing metadata may omit lazily resolved files. Offer explicit source
    /// discovery when opening the version picker; never preload it for browse rows.
    var playbackInventoryRequiresEnrichment: Bool { get }

    // MARK: Library browsing

    /// False for profile-local projections such as downloaded media, whose
    /// libraries must not read or replace the shared server-viewer inventory.
    var sharesLibraryInventoryAcrossProfiles: Bool { get }

    /// Top-level libraries/views available to the user.
    func libraries() async throws -> [MediaLibrary]

    /// "Continue Watching" — resumable items and the provider's next-up episodes.
    /// Mark `MediaItem.isServerWatchHistoryMember` only for cards returned in the
    /// viewer's server-owned history feed, never for a local resume record alone.
    /// `Int.max` requests the complete feed; network providers must page with
    /// bounded request sizes rather than send that value as a server limit.
    func continueWatching(limit: Int) async throws -> [MediaItem]

    /// The same Resume/Next Up feeds, optionally omitting extra parent-series
    /// recency reads. Use `Int.max` when membership, rather than ordering, is needed.
    func continueWatching(limit: Int, includeSeriesRecency: Bool) async throws -> [MediaItem]

    /// Recently added items across the user's libraries.
    func latest(limit: Int) async throws -> [MediaItem]

    /// Continues the exact Home feed in provider order, not an unrestricted library.
    func homeRowPage(_ feed: HomeRowFeed, startIndex: Int, limit: Int) async throws -> HomeRowPage

    func libraryRecentlyAddedPage(in libraryID: String, kind: MediaItemKind, startIndex: Int, limit: Int) async throws -> HomeRowPage

    /// "Continue Watching" restricted to the given libraries, used by the Home
    /// aggregator to honour the user's per-library Home-visibility *at fetch
    /// time* — and, crucially, to stamp each returned item's `libraryID` so
    /// providers whose feeds don't otherwise report the owning library (Jellyfin
    /// episodes) can still be attributed and filtered everywhere on Home.
    ///
    /// `libraryIDs == nil` means "no restriction" — identical to
    /// ``continueWatching(limit:)``. Providers that already tag items with their
    /// library (Plex, via `librarySectionID`) inherit the default below, which
    /// ignores the restriction and lets the row-level filter do the work.
    func continueWatching(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem]

    /// Validates library provenance, including account-qualified sources when
    /// one logical library spans multiple servers.
    func contains(_ item: MediaItem, inLibrary libraryID: String) -> Bool

    /// Recently added items restricted to the given libraries. See
    /// ``continueWatching(limit:inLibraries:)`` for the scoping/tagging contract.
    func latest(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem]

    /// Completes local container watch state for a bounded Recently Added batch.
    /// Server providers already include their authoritative user state in feeds.
    func recentlyAddedWatchState(_ items: [MediaItem]) async throws -> [MediaItem]

    /// Full presentation metadata without probe-capable playback preparation.
    func item(id: String) async throws -> MediaItem

    /// Fresh watch-state evidence. Providers with presentation-only runtime
    /// fallbacks can exclude them from tracker edition checks here.
    func trackerHistoryItem(id: String) async throws -> MediaItem

    /// Authoritative file inventory for explicit playback or version selection.
    /// This may trigger expensive server-side probing even without opening a stream.
    /// Unlike browsing detail, unresolved source discovery must throw rather than
    /// return a placeholder that could bypass the version picker.
    func playbackItem(id: String) async throws -> MediaItem

    /// Resolve a user-imported external title without opening a playback engine.
    func externalMediaLink(for itemID: String, mediaSourceID: String?) async throws -> ExternalMediaLink

    /// Trailers / preview clips for an item (movie or series).
    ///
    /// Returned items are ordinary playable `MediaItem`s whose `id` resolves to a
    /// stream through this same provider's `playbackInfo(for:)`, so callers can
    /// hand a trailer straight to the player like any other leaf. Empty when the
    /// backend has no (playable) trailer for the item.
    func trailers(for itemID: String) async throws -> [MediaItem]

    /// Trailers attached to this movie that can play without leaving the player.
    func cinemaTrailers(for itemID: String) async throws -> [MediaItem]

    /// A sparse feature needs unambiguous viewer-library evidence when a library is hidden.
    func cinemaFeatureLibraryID(for itemID: String) async throws -> String?

    /// Server-selected clips in presentation order, excluding the main feature.
    /// Resolve library membership when sparse trailer metadata would otherwise
    /// cross a profile's hidden-library boundary.
    func cinemaPreviews(for item: MediaItem, trailerCount: Int, requiresLibraryID: Bool) async throws -> [CinemaPreview]

    /// Local, playable bonus videos attached to an item.
    ///
    /// Each extra is an ordinary provider item and must resolve through the same
    /// playback path as its parent. Hosted/licensed online clips are excluded;
    /// online trailers remain a separate hero fallback.
    func extras(for itemID: String) async throws -> [MediaExtra]

    /// The title's theme song as a credential-free playback source, or `nil`
    /// when the backend and fallback archive have no theme.
    func themeMusic(for itemID: String) async throws -> ThemeMusic?

    /// Children of a container (season → episodes, series → seasons, …).
    ///
    /// Intended for small containers whose contents fit comfortably in one
    /// request. For potentially large containers (top-level libraries with
    /// hundreds of items) use `items(in:page:)` instead so the UI can page.
    func children(of itemID: String) async throws -> [MediaItem]

    /// Library episodes for a specific season of a series, in playback order.
    func episodes(inSeason seasonID: String, ofSeries seriesID: String) async throws -> [MediaItem]

    /// A single page of a container's children, for scalable browsing of large
    /// libraries. Implementations request only `page.limit` items starting at
    /// `page.startIndex`, ordered by `page.sort`, and report the container's
    /// `totalCount` so callers can lazily fetch further pages on demand.
    ///
    /// `kind` is the container's kind (e.g. `.movie`/`.series` for a library
    /// view) so the provider can pick its most efficient, indexed query for that
    /// content type rather than an unbounded folder enumeration.
    ///
    /// All pages of a single browse session must be requested with the *same*
    /// `page.sort` so the sparse, index-addressed grid stays consistent; changing
    /// the sort means restarting paging from `startIndex` 0.
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage

    /// The server's collection list for this library context, ordered/paged as
    /// collections. Servers may return their user-visible global list instead
    /// of library-specific groups. Do not reconstruct membership client-side.
    /// This is distinct from browsing a collection's members.
    /// Providers advertise support with `ProviderCapability.libraryCollections`.
    /// Unsupported providers throw `.notFound`, never a misleading empty page.
    func collections(in libraryID: String, page: PageRequest) async throws -> MediaPage

    /// Optional, incomplete discovery updates. Only the returned page is authoritative.
    func collections(
        in libraryID: String, page: PageRequest,
        progress: @escaping @Sendable (LibraryCollectionProgress) async -> Void
    ) async throws -> MediaPage

    /// Collections owned by or shared with the current server viewer, including
    /// ones not published in a library. Advertise `.personalCollections`.
    func personalCollections(page: PageRequest) async throws -> MediaPage

    /// Members of a server-defined collection, not a library's collection list.
    /// Preserve the server's collection order (including smart/custom ordering);
    /// `page.sort` is deliberately ignored. Do not filter members to collections.
    func collectionMembers(of collectionID: String, page: PageRequest) async throws -> MediaPage

    /// Video playlists with at least one member in this library. A playlist
    /// spanning libraries appears in each matching library.
    func videoPlaylists(in libraryID: String, page: PageRequest) async throws -> MediaPage

    /// Full playlist in the server's authored order, including other libraries.
    /// `page.sort` is ignored. Music playlists use `MusicProvider` instead.
    func videoPlaylistMembers(of playlistID: String, page: PageRequest) async throws -> MediaPage

    /// The alphabet fast-scroll index for a container browsed by **name**: for
    /// each present letter, the 0-based index of its first item in the current
    /// sort. Powers the trailing A–Z rail on the library grid.
    ///
    /// Only meaningful for `sort.field == .name`; providers return an empty
    /// array for every other sort (there is no letter to jump to) and callers
    /// hide the rail when it's empty. The default is empty, so the rail is a
    /// purely additive capability. Providers without cheap native offsets may
    /// return deferred entries and resolve them through `letterPosition`.
    func letterIndex(in containerID: String, kind: MediaItemKind, sort: SortDescriptor) async throws -> [LibraryLetterIndexEntry]
    /// Resolves a deferred letter target in this exact library/order. Nil means
    /// no matching titles; unavailable or incomplete sources must throw.
    func letterPosition(in containerID: String, kind: MediaItemKind, letter: String,
                        sort: SortDescriptor) async throws -> Int?

    /// Library Recommended shelves from Plex hubs or MediaBrowser movie
    /// recommendations. Omit empty shelves and duplicates of canonical Resume
    /// and Latest feeds. `limit` caps cards per row; Home uses `homeHubs` to
    /// distinguish native defaults from optional recommendations.
    func libraryHubs(libraryID: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection]

    /// Home-specific recommendations. The arranger may additionally enumerate
    /// optional library recommendations; normal Home loads need only its selected rows.
    func homeHubs(
        libraryID: String, kind: MediaItemKind, limit: Int, includeUnpromoted: Bool
    ) async throws -> [LibrarySection]

    /// Provider-style Home can separate MediaBrowser's Resume and Next Up feeds
    /// without changing Continue Watching used by details and other clients.
    func homeContinueWatching(
        limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool
    ) async throws -> [MediaItem]

    func homeNextUp(libraryID: String, limit: Int) async throws -> [MediaItem]

    /// Nil explicitly means this provider does not expose a Home layout.
    /// Transport, permission and decoding failures must throw instead.
    func serverHomeLayout() async throws -> ServerHomeLayout?

    func serverHomeItems(
        section: ServerHomeSection, limit: Int, excludingLibraryIDs: Set<String>
    ) async throws -> [MediaItem]

    /// One refresh-scoped batch lets providers share a library's hub payload.
    func serverHomeItems(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<[MediaItem], AppError>]

    func serverHomeContent(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<ServerHomeRowContent, AppError>]

    // MARK: Search

    /// Search the user's libraries for items matching a free-text query.
    ///
    /// Implementations search across the playable content types (movies, series,
    /// episodes) and return at most `limit` items. Callers debounce input and
    /// guard against stale responses, so this need only perform a single query.
    func search(query: String, limit: Int) async throws -> [MediaItem]

    /// True only when a keystroke cannot trigger network search or catalog synchronization.
    var searchesOnDevice: Bool { get }

    /// Search, **excluding** the given libraries — used to keep **app-wide
    /// disabled** libraries out of Search results. `disabledLibraryIDs` are the
    /// provider-local library ids the user turned off app-wide; an empty array
    /// means "no exclusions" (identical to ``search(query:limit:)``).
    ///
    /// Callers pass this only when an account actually has a disabled library, so
    /// the common path stays a single unscoped query. Providers that can attribute
    /// a result to its library (Plex via `librarySectionID`) post-filter; providers
    /// that can't (Jellyfin) scope the query to the *remaining enabled* libraries
    /// and tag results. The default ignores the exclusions (safe fail-open).
    func search(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> [MediaItem]

    /// Interactive Search may also retrieve titles credited to a matching person.
    /// Return the matching native credits in `people` and keep the same library scope.
    func searchIncludingCredits(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> MediaSearchPage

    // MARK: Playback

    /// Resolve a playable stream (+ tracks + resume point) for an item.
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest

    /// Resolve a playable stream, optionally forcing the server to transcode.
    ///
    /// When `forceTranscode` is `true`, the provider bypasses direct play/stream
    /// and asks the server for a transcoded stream. This is the automatic
    /// fallback the player uses when a direct-play stream fails to load in
    /// AVPlayer. Providers that can't force a transcode inherit a default that
    /// ignores the flag (so this stays additive — `false` == current behaviour).
    func playbackInfo(for itemID: String, forceTranscode: Bool) async throws -> PlaybackRequest

    /// Resolve a playable stream for a **specific media source** (version) of an
    /// item — used when a title has several sources (e.g. 4K HDR vs 1080p) and
    /// the user picked one in the version picker.
    ///
    /// `mediaSourceID` is the `MediaVersion.id` chosen; `nil` means "use the
    /// provider/server default source" (identical to `playbackInfo(for:
    /// forceTranscode:)`). Providers that don't expose multiple sources inherit a
    /// default that ignores the id, so this is fully additive — existing
    /// conformers and test doubles need no changes.
    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest

    /// Resolve only an already selected file for bounded detail preparation.
    /// Never discovers versions, downloads sidecars or starts a playback session.
    /// Unsupported providers return nil; ordinary Play still uses playbackInfo.
    func playbackPreparationLocator(
        for itemID: String, mediaSourceID: String
    ) async throws -> NetworkFileLocator?

    /// Report progress so the server keeps resume points in sync.
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws

    // MARK: Subtitles

    /// Search remote subtitle services for subtitles matching `language`
    /// (an ISO code), honouring the SDH/Forced accessibility `preference`
    /// (passed through natively where the backend supports it, e.g. Plex).
    /// Returns candidates that can be downloaded onto the server.
    func remoteSubtitleSearch(itemID: String, language: String, preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle]

    /// Ask the server to download a previously-searched remote subtitle and
    /// attach it to the item, so every client sees it.
    func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws

    /// The item's current subtitle tracks, fetched *without* starting a new
    /// playback/transcode session — used to observe a just-downloaded subtitle so
    /// it can be hot-loaded into the running player. Default: none.
    func subtitleTracks(forItemID itemID: String) async throws -> [MediaTrack]

    /// Session-aware counterparts. Defaults preserve existing item-scoped providers.
    func remoteSubtitleSearch(context: RemoteSubtitleContext, language: String,
                              preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle]
    /// A provider receipt may identify the exact attached sidecar. Returning nil
    /// uses the shared refresh/poll path; it never requires another playback start.
    func downloadRemoteSubtitle(context: RemoteSubtitleContext, subtitleID: String) async throws -> MediaTrack?
    func subtitleTracks(context: RemoteSubtitleContext) async throws -> [MediaTrack]

    // MARK: Skip segments

    /// Server-detected structural segments (intro, credits, …) for an item, used
    /// to offer the in-player Skip Intro/Credits button. Jellyfin exposes these
    /// via `/MediaSegments`, Plex via metadata markers. Best-effort: a provider
    /// or server without marker support returns an empty array.
    func mediaSegments(for itemID: String) async throws -> [MediaSegment]

    // MARK: Images

    /// Absolute URL for an item's artwork, or `nil` if unavailable.
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL?

    /// Reattaches this provider's current credential to a persisted,
    /// credential-free image resource URL.
    ///
    /// Persistence strips secrets but preserves host/path/non-sensitive query
    /// identity. Providers with signed image URLs override this to rebuild a
    /// request for the same resource; public-image providers inherit passthrough.
    func reauthenticatedImageURL(
        _ persistedURL: URL,
        maxWidth: Int?
    ) -> URL?

    /// Whether `persistedURL` identifies an image resource belonging to this
    /// provider/account. Implementations must validate origin and provider path
    /// before returning true; callers use this before attaching credentials.
    func ownsPersistedImageURL(_ persistedURL: URL) -> Bool

    // MARK: People

    /// Items in the viewer's **own library** featuring `personID`, newest first.
    ///
    /// This is the durable half of a person page. It needs no third party: the id
    /// is the source's own (a Jellyfin/Emby person GUID, a Plex `actor:<n>`, a
    /// `tmdb:person:<n>` for shares), every result is a real library item that
    /// plays, and no title-matching step can mis-bind it. A metadata outage costs
    /// the page its biography, not its usefulness.
    ///
    /// Best-effort: a provider that cannot query by person returns an empty array.
    func items(withPerson personID: String, limit: Int) async throws -> [MediaItem]

    /// The person themselves, when the source can describe one — chiefly for a
    /// biography, which never comes attached to an item's cast list.
    ///
    /// `nil` when the source has no person records or the lookup fails, in which
    /// case a person page simply shows no biography.
    func person(id: String) async throws -> MediaPerson?

    /// A person keyed by the source's own GLOBAL handle, when it keeps one
    /// distinct from the id carried on a title's cast list.
    ///
    /// Exists for Plex, where the two really are different things: a `<Role>`
    /// carries a per-section tag id AND an account-level `plex://person/<hex>`
    /// guid, and only the guid resolves against the service that holds
    /// biographies. Every other provider ignores this and answers `nil`.
    func person(externalID: String, name: String) async -> MediaPerson?

    /// The same two lookups keyed by **name** instead of id, for asking a server
    /// about someone it did not introduce.
    ///
    /// Person ids are per-server — a Jellyfin GUID means nothing to Plex — so a
    /// name is the only identity that crosses them. That is far safer for people
    /// than it would be for titles: two different actors sharing a name *and*
    /// both appearing in one personal library is vanishingly rare, whereas title
    /// collisions are common enough to have their own matcher. These are only
    /// ever used for the viewer's *other* servers; the one the person came from
    /// is always asked by its own exact id.
    func items(withPersonNamed name: String, limit: Int) async throws -> [MediaItem]

    /// A person looked up by name, chiefly so a second server can supply a
    /// biography the first one lacks — without involving any third party.
    func person(named name: String) async throws -> MediaPerson?

    // MARK: Connection locality

    /// How reachable this provider's *currently active* server connection is
    /// from the device (same-LAN vs remote/Tailscale). Drives best-source
    /// selection so a merged title plays from the local copy when one exists.
    ///
    /// The default derives locality from the session's `baseURL`. Providers that
    /// dynamically pick among several advertised connections at runtime (Plex,
    /// which may fail over LAN → remote → relay) **must** override this to report
    /// the *resolved* connection, because a Plex server advertises its own LAN
    /// address even to remote clients — trusting `baseURL` alone would
    /// mis-classify a Tailscale-reached server as local.
    var connectionLocality: SourceLocality { get }
}

/// Additive capability for providers whose indexed library also has a distinct
/// file-tree view. Feature layers can offer a provider-neutral "Browse Files"
/// action without assuming a provider kind or a synthetic container id.
public protocol MediaFileBrowsing: Sendable {
    var fileBrowserLibrary: MediaLibrary { get }
    var rawFileBrowserRootID: String { get }
}

public extension MediaFileBrowsing {
    var rawFileBrowserRootID: String { fileBrowserLibrary.id }
}

/// Additive capability for providers or container types that support only a
/// subset of the app-wide sort menu. Feature layers fall back to every
/// `SortField` when this capability is absent.
public protocol MediaSortFieldProviding: Sendable {
    func supportedSortFields(
        in containerID: String,
        kind: MediaItemKind
    ) -> [SortField]
}

/// Optional provider capability used by UI surfaces to report genuine user
/// browsing. Background indexers/fan-out never call this protocol, so providers
/// can prioritize interactive work without mistaking internal requests for user
/// activity.
public protocol InteractiveBrowseActivityReporting: Sendable {
    func noteInteractiveBrowseActivity() async
}

// MARK: - Persisted provider URLs

/// Exact URL identity used before a provider reattaches credentials to a saved
/// image resource.
///
/// The returned path is relative to the provider's configured base path. Scheme,
/// host, and effective port must all match, so a path that merely resembles a
/// provider endpoint on Plex Discover or a CDN is never adopted as local art.
public enum MediaProviderURLIdentity {
    /// Prefer the specific proxy prefix when approved bases share an origin.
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
              // Nearly every call compares against a base on another host.
              // Hosts that differ this way can't normalize to the same origin,
              // so that's settled without building and validating either one.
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

    /// False only when two hosts cannot normalize alike: ``NetworkOrigin``
    /// trims whitespace, drops IPv6 brackets and lowercases, so hosts that
    /// still differ ignoring case and brackets never share an origin.
    static func hostsMayMatch(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        func bare(_ host: String) -> Substring {
            host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2
                ? host.dropFirst().dropLast()
                : host[...]
        }
        if bare(lhs).lowercased() == bare(rhs).lowercased() { return true }
        // Only edge whitespace can be trimmed. Don't walk both hostnames for
        // every unrelated connection of every poster in a Watchlist refresh.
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

// Providers that don't support remote subtitle search/download (or test
// doubles) inherit safe no-ops, so adding the capability never forces every
// conformer to implement it.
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

    /// Default: no alphabet index (the A–Z rail stays hidden). Providers that
    /// can cheaply resolve per-letter offsets for a name-sorted library
    /// (Jellyfin via `NameLessThan` counts, Plex via the `firstCharacter`
    /// facet) override this; test doubles and the cross-server aggregate inherit
    /// the safe empty result.
    func letterIndex(in containerID: String, kind: MediaItemKind, sort: SortDescriptor) async throws -> [LibraryLetterIndexEntry] { [] }

    func letterPosition(in containerID: String, kind: MediaItemKind, letter: String,
                        sort: SortDescriptor) async throws -> Int? {
        try await letterIndex(in: containerID, kind: kind, sort: sort)
            .first { $0.letter == letter }?.startIndex
    }

    /// Providers without library recommendations inherit an empty inventory.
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

    /// Default: cannot query by person, so a person page shows no library credits
    /// for this source rather than failing. Jellyfin/Emby (`PersonIds`), Plex
    /// (`actor`) and the share catalog (its persisted cast) override this.
    func items(withPerson personID: String, limit: Int) async throws -> [MediaItem] { [] }

    /// Default: the source keeps no person records, so no biography.
    func person(id: String) async throws -> MediaPerson? { nil }
    func person(externalID: String, name: String) async -> MediaPerson? { nil }

    /// Default: cannot look a person up by name, so this source contributes
    /// nothing to another server's person page.
    func items(withPersonNamed name: String, limit: Int) async throws -> [MediaItem] { [] }

    /// Default: no person records to search by name.
    func person(named name: String) async throws -> MediaPerson? { nil }

    var searchesOnDevice: Bool { false }

    func searchIncludingCredits(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> MediaSearchPage {
        let titles = try await search(query: query, limit: limit, excludingLibraries: disabledLibraryIDs)
        return MediaSearchPage(candidates: titles, query: LibrarySearchQuery(query), limit: limit)
    }

    /// Providers with scoped server queries can filter before retrieval. A sparse
    /// unscoped row cannot prove membership when a library is explicitly excluded.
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

    /// Convenience: search with the default (no-op) preference. Keeps existing
    /// callers/tests that don't care about the SDH/Forced knobs working.
    func remoteSubtitleSearch(itemID: String, language: String) async throws -> [RemoteSubtitle] {
        try await remoteSubtitleSearch(itemID: itemID, language: language, preference: .default)
    }

    /// Default: no skip segments. Providers backed by a server marker source
    /// (Jellyfin `/MediaSegments`, Plex metadata markers) override this; test
    /// doubles and marker-less servers inherit the safe empty result.
    func mediaSegments(for itemID: String) async throws -> [MediaSegment] { [] }

    /// Default: ignore the library restriction and resolve the unscoped feed.
    /// Providers that surface the owning library by other means (Plex tags items
    /// with `librarySectionID`) inherit this; only providers that must scope the
    /// fetch to learn provenance (Jellyfin) override it.
    func continueWatching(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        try await continueWatching(limit: limit)
    }

    func contains(_ item: MediaItem, inLibrary libraryID: String) -> Bool {
        item.libraryID == libraryID
    }

    /// Default: ignore the library restriction. See
    /// ``continueWatching(limit:inLibraries:)``.
    func latest(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        try await latest(limit: limit)
    }

    func recentlyAddedWatchState(_ items: [MediaItem]) async throws -> [MediaItem] {
        items
    }

    /// Default: no trailers. Providers that can surface them (Jellyfin local
    /// trailers, Plex extras) override this; test doubles and other conformers
    /// inherit the safe empty result, so adding the capability stays additive.
    func trailers(for itemID: String) async throws -> [MediaItem] { [] }
    func cinemaTrailers(for itemID: String) async throws -> [MediaItem] {
        try await trailers(for: itemID).filter { !$0.isYouTubeTrailer && !$0.opensExternalSource }
    }
    func cinemaFeatureLibraryID(for itemID: String) async throws -> String? { nil }

    func cinemaPreviews(for item: MediaItem, trailerCount: Int, requiresLibraryID: Bool) async throws -> [CinemaPreview] { [] }

    func cinemaPreviews(for item: MediaItem, trailerCount: Int) async throws -> [CinemaPreview] {
        try await cinemaPreviews(for: item, trailerCount: trailerCount, requiresLibraryID: false)
    }

    /// Default: no attached local extras.
    func extras(for itemID: String) async throws -> [MediaExtra] { [] }

    /// Default: no theme. Jellyfin and Plex override this; media shares,
    /// trailers, aggregates, and test doubles remain graceful no-ops.
    func themeMusic(for itemID: String) async throws -> ThemeMusic? { nil }

    /// Default: ignore `forceTranscode` and resolve normally. Providers that can
    /// force a server-side transcode (Jellyfin, Plex) override this; test doubles
    /// and other conformers inherit the safe pass-through.
    func playbackInfo(for itemID: String, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID)
    }

    /// Default: ignore `mediaSourceID` and resolve the provider's default source,
    /// honouring `forceTranscode`. Providers that expose multiple media sources
    /// (Jellyfin) override this to target the chosen version; everyone else
    /// inherits this additive pass-through.
    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID, forceTranscode: forceTranscode)
    }

    func playbackPreparationLocator(
        for itemID: String, mediaSourceID: String
    ) async throws -> NetworkFileLocator? { nil }

    /// Default: classify locality from the session's persisted `baseURL` host.
    /// Correct for single-URL backends (Jellyfin, manually-entered hosts); Plex
    /// overrides this to classify the connection its resolver actually selected.
    var connectionLocality: SourceLocality {
        SourceLocalityClassifier.classify(url: session.server.baseURL)
    }
}

public enum LibraryCollectionPresentation: Equatable, Sendable {
    case individualItems
    case serverDefault
}

/// A request for one page of a container's children.
public struct PageRequest: Equatable, Sendable {
    /// Zero-based index of the first item to fetch.
    public var startIndex: Int
    /// Maximum number of items to fetch in this page.
    public var limit: Int
    /// How the container's children should be ordered. All pages of a browse
    /// session share one descriptor; changing it restarts paging from index 0.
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

    /// Default page size tuned for a tvOS 10-foot grid: large enough to fill the
    /// screen and minimise round trips, small enough to load quickly.
    public static let defaultLimit = 60

    /// The request for the page that follows this one, preserving the sort order.
    public func next() -> PageRequest {
        PageRequest(
            startIndex: startIndex + limit, limit: limit, sort: sort, filters: filters,
            collectionPresentation: collectionPresentation
        )
    }
}

/// The attribute a library grid is ordered by. Provider-agnostic; each provider
/// maps these onto its own native sort keys.
public enum SortField: String, CaseIterable, Codable, Sendable {
    /// Alphabetical, by the item's sort name/title.
    case name
    /// When the item was added to the library.
    case dateAdded
    /// When the newest addition among a series' episodes entered the library.
    case lastEpisodeDateAdded
    /// The item's original release/premiere date.
    case releaseDate
    /// Audience/community score.
    case communityRating
    /// Total runtime/duration.
    case runtime
    /// Server-shuffled random order.
    case random
    case year
    case criticRating
    case userRating
    case contentRating
    case progress
    case plays
    case lastPlayed

    /// Providers without an explicit capability contract retain their original
    /// options, rather than accidentally advertising newly added server keys.
    public static let legacyFields: [Self] = [
        .name, .dateAdded, .releaseDate, .communityRating, .runtime, .random
    ]

    /// A short, human-readable label for a sort menu.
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

    /// Natural first direction when a user selects this field. Alphabetical names
    /// start A→Z; dates, ratings, runtime, and random order put the newest/highest
    /// values first.
    public var defaultDirection: SortDirection {
        self == .name || self == .contentRating ? .ascending : .descending
    }
}

/// The direction a `SortField` is ordered in.
public enum SortDirection: String, CaseIterable, Codable, Sendable {
    case ascending
    case descending

    /// A short, human-readable label for a sort menu.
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

/// A library sort order: which `SortField` and in which `SortDirection`.
public struct SortDescriptor: Equatable, Codable, Sendable {
    public var field: SortField
    public var direction: SortDirection

    public init(field: SortField, direction: SortDirection) {
        self.field = field
        self.direction = direction
    }

    /// The default order for a freshly opened library: name, ascending.
    public static let `default` = SortDescriptor(field: .name, direction: .ascending)
}

/// Incomplete discovery, with candidate-check counts distinct from the collection count.
public struct LibraryCollectionProgress: Equatable, Sendable {
    /// Confirmed members of the library in an append-only prefix of the final sort order.
    public let items: [MediaItem]
    public let checked: Int
    public let total: Int

    public init(items: [MediaItem], checked: Int, total: Int) {
        self.items = items
        self.checked = checked
        self.total = total
    }
}

/// One page of a container's children plus the total available, so callers can
/// page lazily without over-fetching large libraries.
public struct MediaPage: Equatable, Sendable {
    public var items: [MediaItem]
    /// Zero-based index of `items.first` within the full container.
    public var startIndex: Int
    /// Total number of items in the container across all pages.
    public var totalCount: Int

    public init(items: [MediaItem], startIndex: Int, totalCount: Int) {
        self.items = items
        self.startIndex = startIndex
        self.totalCount = totalCount
    }

    /// Index one past the last item in this page.
    public var endIndex: Int { startIndex + items.count }

    /// Whether more items remain beyond this page.
    public var hasMore: Bool { endIndex < totalCount }
}

/// Lifecycle events reported during playback.
public enum PlaybackEvent: String, Sendable {
    case start
    case progress
    case pause
    case unpause
    case stop
}

/// Artwork variants a provider can serve.
public enum ImageKind: String, Sendable {
    case primary
    case backdrop
    case thumb
    case logo
}

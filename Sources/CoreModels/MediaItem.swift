import Foundation

/// A kind of playable/browsable media item, provider-agnostic.
public enum MediaItemKind: String, Codable, Sendable {
    case movie
    case series
    case season
    case episode
    case video
    case folder
    /// A library root whose title inventory includes both movies and series.
    case mixedLibrary
    case collection
    case playlist
    case unknown
}

public extension MediaItemKind {
    /// True for container kinds that hold no media of their own, so handing one
    /// to the player is always an error: Jellyfin answers `PlaybackInfo` with a
    /// 500 and Plex reports `notFound`, both surfacing as a generic "we couldn't
    /// find what you were looking for".
    ///
    /// A Play tap on one of these must first resolve a concrete episode via
    /// ``HeroPlayTargetResolver``. Seasons matter as much as series here: Plex
    /// and Jellyfin both return SEASONS in Recently Added for a show, so a season
    /// reaches the hero and its Play button as readily as a series does.
    ///
    /// Deliberately not a general "is this playable" test — `.folder`,
    /// `.collection` and `.unknown` keep their existing pass-through behaviour
    /// rather than being rerouted on a guess.
    var needsPlaybackTargetResolution: Bool {
        self == .series || self == .season
    }
}

/// Library-availability of a title, independent of any single provider.
///
/// Mirrors Overseerr/Jellyseerr's `MediaStatus` enum (raw values are wire-stable
/// with that API) so a Seerr-sourced **featured** item can carry whether it's
/// already in the library, in-flight, or requestable. `nil` on a `MediaItem`
/// means "not applicable / unknown" (e.g. an ordinary library item that never
/// came from Seerr). Used to pick the right hero CTA — Request vs. Pending vs.
/// Available — without the UI importing the Seerr module.
public enum MediaAvailabilityStatus: Int, Codable, Sendable, Equatable, CaseIterable {
    /// Never requested / not tracked by the discovery backend.
    case unknown = 1
    /// A request exists and is awaiting approval.
    case pending = 2
    /// Approved and handed to Radarr/Sonarr (downloading).
    case processing = 3
    /// Some seasons (TV) or parts are available.
    case partiallyAvailable = 4
    /// Fully available to stream in the library.
    case available = 5
    /// Was available, since removed.
    case deleted = 6

    /// Whether a one-tap "Request" makes sense for this state (nothing is in
    /// flight or already available).
    public var isRequestable: Bool {
        switch self {
        case .unknown, .deleted: return true
        case .pending, .processing, .partiallyAvailable, .available: return false
        }
    }
}

/// A provider-agnostic cast/crew member shown on a detail page. For anime the
/// `Actor` entries are the voice cast, with `role` holding the voiced character.
public struct MediaPerson: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// The character played/voiced, when the provider reports one (actors only).
    public var role: String?
    /// Provider-native role kind, e.g. `Actor`, `GuestStar`, `Director`,
    /// `Writer`, `Producer`. Used to separate cast from crew in the UI.
    public var kind: String?
    /// Headshot artwork, when the person has an image on the server.
    public var imageURL: URL?
    /// The person's biography, when the source can supply one.
    ///
    /// Optional and fetched separately: it never arrives with the item's cast
    /// list, only from a direct lookup of the person, and not every source has
    /// one. Being `Optional` also keeps decoding compatible with cast records
    /// persisted before this existed (a missing key decodes to `nil`).
    public var biography: String?
    /// The source's own GLOBAL handle for this person, when it keeps one that
    /// differs from `id`.
    ///
    /// Plex needs this and nothing else does: its `id` here is a per-section tag
    /// id, meaningless outside the library it came from, while a `<Role>` also
    /// carries `plex://person/<hex>` — an account-level guid, and the only
    /// handle that resolves against the service where Plex actually keeps
    /// biographies. Kept as its own field rather than packed into `id`, which is
    /// parsed for the tag id that person-credit filters need.
    ///
    /// Optional, so records persisted before it existed still decode.
    public var externalID: String?
    /// Title-scoped cross-provider credit match, used only to join portrait cards.
    /// Never replaces the source's person route or biography handle.
    public var creditIdentity: String?
    /// A short factual line about the person — birth year and birthplace, when
    /// the source keeps them. Already formatted, because what is available
    /// varies by source and only the source knows which parts it has.
    public var lifeSummary: String?

    public init(
        id: String,
        name: String,
        role: String? = nil,
        kind: String? = nil,
        imageURL: URL? = nil,
        biography: String? = nil,
        externalID: String? = nil,
        lifeSummary: String? = nil,
        creditIdentity: String? = nil
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.kind = kind
        self.imageURL = imageURL
        self.biography = biography
        self.externalID = externalID
        self.lifeSummary = lifeSummary
        self.creditIdentity = creditIdentity
    }

    /// True for on-screen/voice talent (vs. crew), used to build the "Cast" row.
    public var isCast: Bool {
        switch kind?.lowercased() {
        case "actor", "gueststar", nil: return true
        default: return false
        }
    }
}

/// Physical provider identity, never a global catalogue id or a title string.
public struct MediaItemSourceIdentity: Hashable, Sendable {
    public var accountID: String
    public var itemID: String

    public init(accountID: String, itemID: String) {
        self.accountID = accountID
        self.itemID = itemID
    }

    public func matches(_ item: MediaItem) -> Bool {
        item.sourceAccountID == accountID && item.id == itemID
    }
}

/// Metadata-only identity borrowed from a structurally recognized catalog title.
/// It contains neither artwork URLs nor a playable provider route.
public struct ArtworkLookupSubject: Codable, Hashable, Sendable {
    public let id: String
    public let kind: MediaItemKind
    public let title: String // l10n:content - catalog media title, not application copy
    public let parentTitle: String?
    public let productionYear: Int?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let seriesID: String?
    public let providerIDs: [String: String]
    public let genres: [String]
    public let tags: [String]
    public let allowsTitleBasedMetadataMatching: Bool

    public init?(catalog item: MediaItem) {
        guard [.movie, .video, .series, .season, .episode].contains(item.kind) else { return nil }
        id = item.id
        kind = item.kind
        title = item.title
        parentTitle = item.parentTitle
        productionYear = item.productionYear
        seasonNumber = item.seasonNumber
        episodeNumber = item.episodeNumber
        seriesID = item.seriesID
        providerIDs = item.providerIDs
        genres = item.genres
        tags = item.tags
        allowsTitleBasedMetadataMatching = item.allowsTitleBasedMetadataMatching
    }

    fileprivate var isSupported: Bool {
        [.movie, .video, .series, .season, .episode].contains(kind)
    }
}

/// A provider-agnostic media item.
///
/// Providers map their native item shapes onto this type so feature code never
/// imports a provider module.
public struct MediaItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// Stable Plozz identity used only for durable Watchlist presentation/focus.
    /// Provider addressing continues to use `id` and `sources`.
    public var watchlistAliasID: MediaAliasID?
    /// When this title was added to Watchlist, not to a provider's library.
    public var watchlistAddedAt: Date?
    /// Provider-owned folder route for inspecting this title's original files.
    /// Addressed on `sourceAccountID`, independently of playback source selection.
    public var fileBrowserContainerID: String?
    /// Catalog-qualified metadata identity for artwork on a physical folder.
    /// This never changes the folder's navigation or playback identity.
    public var artworkLookupSubject: ArtworkLookupSubject?
    public var stablePresentationID: String {
        if let watchlistAliasID {
            return "watchlist:\(watchlistAliasID)"
        }
        if let sourceAccountID {
            return "account:\(sourceAccountID):\(id)"
        }
        return id
    }
    public var title: String  // l10n:content — media title (server/provider content)
    /// The title in the work's original/production language, when the server
    /// records one distinct from the (often localised) display `title`. Foreign
    /// films routinely carry e.g. a Spanish display title with the original
    /// English title here. Used as an extra cross-server discovery query so a
    /// title named differently on each server is still found and matched by id.
    public var originalTitle: String?
    /// Confirmed original language, not an available audio track or classification heuristic.
    public var originalLanguage: String?
    public var seriesStatus: MediaSeriesStatus?
    /// Whole-title catalog totals, never counts of locally available or unwatched episodes.
    public var catalogSeasonCount: Int?
    public var catalogEpisodeCount: Int?
    public var kind: MediaItemKind
    /// Explicit provider/presentation classification, never inferred from a title.
    public var isTrailer: Bool = false
    public var isExtra: Bool = false
    /// A provider's personal video, not a catalog title with a similar name.
    public var isPersonalVideo: Bool = false
    public var overview: String?
    /// Authenticated parent-series text for Home heroes, never an episode synopsis.
    public var seriesSynopsis: MediaSeriesSynopsis?

    /// Series title for an episode, etc.
    public var parentTitle: String?
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    /// Inclusive final episode when the server explicitly identifies a combined file.
    public var episodeNumberEnd: Int?
    public var episodeOrdering: EpisodeOrdering?
    public var productionYear: Int?

    /// The day the title was first released — a movie's premiere or an episode's
    /// original air date (Jellyfin `PremiereDate`, Plex `originallyAvailableAt`).
    ///
    /// Distinct from ``scheduledAirDate``, which exists only on placeholder rows
    /// for episodes that have *not* aired and are in nobody's library: this is a
    /// fact about a real item, and is set on anything the server dates. Distinct
    /// too from ``productionYear``, which is the coarser year the same servers
    /// report and is what most rows show; keep both, since a server routinely
    /// knows one and not the other.
    ///
    /// Providers report a bare calendar day, so it is stored as the date at UTC
    /// midnight and must be **formatted in UTC** — rendering it in the device's
    /// zone shifts a release west of Greenwich back a day.
    public var releaseDate: Date?
    public var librarySortValues: LibrarySortValues?

    /// The content/age-classification certificate, e.g. `TV-14`, `PG-13`, `R`.
    /// Provider-native string (Jellyfin `OfficialRating`); `nil` when unrated or
    /// unreported. Rendered as an outlined badge on the detail hero.
    public var officialRating: String?
    /// Provider-supplied family guidance, separate from the official certificate.
    public var familyGuidance: FamilyGuidanceSummary?

    /// Genre labels for the item, e.g. `["Action", "Adventure"]`. Ordered as the
    /// provider returns them; the detail metadata line shows the first few.
    public var genres: [String]

    /// Cast & crew, ordered as the provider returns them (billing order). Only
    /// populated on the detail fetch; empty for items loaded as rows/cards.
    public var people: [MediaPerson]

    /// Production studios (e.g. `MAPPA`, `Wit Studio`). Only populated on the
    /// detail fetch.
    public var studios: [String]

    /// Free-form tags (e.g. `Isekai`, `Shounen`). Only populated on the detail
    /// fetch.
    public var tags: [String]

    /// Short marketing taglines. Only populated on the detail fetch.
    public var taglines: [String]

    /// For an episode, the id of its owning series, enabling a "Go to Series"
    /// jump from anywhere the episode appears. `nil` for non-episodes or when the
    /// provider doesn't report it.
    public var seriesID: String?

    /// For an episode, the id of its owning season, enabling a "Go to Season"
    /// jump (e.g. from a Continue Watching card). `nil` for non-episodes or when
    /// the provider doesn't report it.
    public var seasonID: String?

    /// Total runtime in seconds, if known.
    public var runtime: TimeInterval?
    /// Saved resume position in seconds.
    public var resumePosition: TimeInterval?
    /// The server returned this card in its Continue Watching or Next Up feed.
    /// A catalog item's progress alone is not evidence of feed membership.
    public var isServerWatchHistoryMember = false
    /// Only the physical source at the top of this merged Home card supplies its history.
    /// Recomputed from the active viewer's playback origin, not persisted in the launch snapshot.
    public var usesPlaybackOriginForHistory = false
    /// Fractional watched progress in `0...1`, if the backend reports it.
    public var playedPercentage: Double?
    /// Provider/library-reported unfinished episodes for a series or season.
    /// `nil` means unknown; never infer this from rounded progress or online metadata.
    public var unwatchedEpisodeCount: Int?
    public var isPlayed: Bool
    /// Whether this profile has completed the title before, independent of its
    /// current resume/completion state. A Plex rewatch can be both historically
    /// watched and currently in progress; keeping those facts separate lets
    /// recommendation surfaces hide seen media without breaking Resume behavior.
    public var hasBeenPlayed: Bool

    /// Primary (poster) artwork.
    public var posterURL: URL?
    /// Width / height of the selected primary cover, not of its backdrop or video.
    public var primaryImageAspectRatio: Double?
    /// The owning series' vertical poster, for episodes. Lets episode cards shown
    /// in a poster grid (Home "Recently Added", library) display the show poster
    /// instead of the episode's own 16:9 still. `nil` for non-episodes.
    public var seriesPosterURL: URL?
    /// Wide/backdrop artwork.
    public var backdropURL: URL?
    /// A higher-resolution backdrop sized for the full-bleed detail hero. Cards
    /// keep using `backdropURL` (a smaller, rail-friendly size); only the hero
    /// reaches for this. `nil` falls back to `backdropURL`.
    public var heroBackdropURL: URL?
    /// Spoiler-safe parent artwork to use when this item has no image of its own
    /// (e.g. an episode with no thumbnail falls back to its series' backdrop).
    /// Never an episode's own frame, so it is safe to show even under spoilers.
    public var fallbackArtworkURL: URL?
    /// Stylized title/logo art (a transparent "clearLogo" PNG) for the detail
    /// hero. For episodes/seasons this is the owning series' logo. `nil` when the
    /// provider has no logo; callers then fall back to TMDb or plain text.
    public var logoURL: URL?

    /// External/critical ratings (IMDb, Rotten Tomatoes, …), in their native
    /// scales. May be enriched asynchronously after the item first loads.
    public var ratings: [ExternalRating]
    /// The server selected the complete display list, including an intentional empty list.
    public var usesProviderRatings: Bool

    /// External database identifiers (e.g. `["Imdb": "tt0111161", "Tmdb": "278"]`),
    /// used by enrichment services to look up additional ratings/metadata.
    public var providerIDs: [String: String]
    /// A fresh catalog response includes all external IDs the provider knows.
    /// Transient: persisted cards must not suppress a later identity refresh.
    public var catalogIdentityIsComplete = false
    /// Discovery-feed attribution, independent of playable server ownership.
    public var discoverySources: [HeroDiscoverySource]
    public var discoveryURLs: [String: URL]
    /// Whether metadata services may identify this item by a fuzzy title search.
    ///
    /// Exact provider-id lookups remain allowed. Direct-share folders and
    /// Personal Videos disable title matching so a folder or home video cannot
    /// silently acquire a similarly named film/show's artwork and metadata.
    public var allowsTitleBasedMetadataMatching: Bool
    /// Field-level origin and optional attribution URL for metadata values.
    public var metadataProvenance: MetadataProvenance
    /// Presentation-aware artwork references. Direct-share local artwork lives here
    /// while the legacy URL fields remain intact as remote fallback.
    public var artworkSelections: [ArtworkSelection]

    /// Library-availability of this title as reported by a discovery backend
    /// (Seerr/Overseerr's `mediaInfo.status`). `nil` for ordinary library items
    /// that never came from discovery. Lets the hero pick Request vs. Pending vs.
    /// Available for a **featured** item without importing the Seerr module.
    public var availability: MediaAvailabilityStatus?
    /// Explicit local ownership/playback proof. A provider library fetch or a
    /// locally validated identity-index source sets this true. Global discovery
    /// records and synced/unvalidated binding hints set it false; account metadata
    /// alone never upgrades it.
    public var locallyValidatedPlayableSource: Bool

    /// A library listing can contain episode metadata without a playable item.
    /// Container records do not need a media source of their own.
    public var isMetadataOnlyEpisode: Bool {
        kind == .episode && !locallyValidatedPlayableSource
    }

    /// When this episode is expected to air, for an episode that has **not aired
    /// yet** and therefore exists nowhere in the user's library.
    ///
    /// Set only on schedule-derived placeholder entries (see
    /// ``isUpcomingUnaired``). `nil` on every real library item — including an
    /// owned episode that happens to have aired recently.
    public var scheduledAirDate: Date?
    /// Whether ``scheduledAirDate`` carries a meaningful time of day. Providers
    /// differ: TheTVDB reports a bare calendar day, AniList an exact instant.
    public var scheduledAirDateHasTime: Bool
    /// Whether the rail should include that exact time in this placeholder's
    /// release caption. Only the nearest upcoming episode gets the extra detail;
    /// repeating times across every future card is noise.
    public var showsScheduledReleaseTime: Bool

    /// Aggregate download progress (`0..<1`) for a not-yet-available **featured**
    /// title currently being fetched by the discovery backend's downloaders
    /// (Seerr → Radarr/Sonarr queue), or `nil` when nothing is downloading. Lets
    /// the hero draw a live progress bar for a requested title without importing
    /// the Seerr module. Transient/live — not part of a title's identity.
    public var downloadProgress: Double?
    /// Request-service queue evidence, including queued items with no measurable
    /// progress. `nil` means this snapshot did not include queue information.
    public var hasRequestDownloadActivity: Bool?

    /// Source-of-truth technical facts about the underlying file (resolution,
    /// HDR/Dolby Vision range, audio codec/channels, …) when the provider reports
    /// them on the detail fetch. Powers the "4K · Dolby Vision · Dolby Atmos"
    /// technical badge row on the detail hero. `nil` for items fetched without
    /// stream metadata (e.g. rows/cards) and for containers (series/season) that
    /// have no single media file.
    public var mediaInfo: MediaSourceMetadata?

    /// A catalog read can omit file choices. Only a matching viewer/item revision
    /// can reuse previously resolved choices for display, never to authorize Play.
    public enum FilePresentationEvidence: Codable, Hashable, Sendable {
        case catalog(String)
        /// A catalog pointer, not evidence that its destination has a stream.
        case streamPointer(String?)
        case resolved(String)
    }
    public var filePresentationEvidence: FilePresentationEvidence?

    /// The `Account.id` this item was fetched from, stamped by the Home/Search
    /// aggregator when content from several providers is merged into one row.
    ///
    /// Providers never set this (they don't know app account ids) — it is `nil`
    /// for items returned directly by a single provider and only populated at the
    /// aggregated entry points, so callers can route a tapped item back to its
    /// owning provider. Once you drill into a single-provider subtree the field
    /// is irrelevant and may be `nil`.
    public var sourceAccountID: String?
    /// Account provenance keyed by credential-free artwork URL identity.
    ///
    /// One item can legitimately combine a poster from one source with a
    /// backdrop/logo donated by another. Keeping provenance per URL lets each
    /// resource be re-signed by its actual account after persistence strips
    /// credentials, even when playback has been retargeted elsewhere.
    public var artworkSourceAccountIDsByURL: [String: String]

    /// URL-specific attribution when artwork shares a field or comes from another
    /// copy of a title. Neither case may inherit unrelated field provenance.
    public var artworkMetadataSourcesByURL: [String: MetadataSource] = [:]

    /// The sole artwork account when every known URL shares one, otherwise nil.
    public var artworkSourceAccountID: String? {
        let accounts = Set(artworkSourceAccountIDsByURL.values)
        return accounts.count == 1 ? accounts.first : nil
    }

    /// Other `Account.id`s that also hold this same title, populated when the
    /// Search aggregator de-duplicates a result that exists on several servers
    /// (e.g. the same movie on both a Jellyfin and a Plex account). The primary
    /// source stays in `sourceAccountID`; these are fallbacks so playback can
    /// still resolve the item if the primary server is unavailable. Empty for
    /// non-merged items.
    public var additionalSourceAccountIDs: [String]

    /// The owning library's **provider-local** id on `sourceAccountID`'s server
    /// (matches `MediaLibrary.id`), stamped by the provider/aggregator so Home
    /// can suppress an item when the user hides its library. Combined with
    /// `sourceAccountID` it yields the `AggregatedLibrary.key`
    /// (`"accountID:libraryID"`) the visibility model is keyed on.
    ///
    /// `nil` when the provider/endpoint didn't report it (older cached items,
    /// un-attributed feeds). Home-visibility filtering treats `nil` as
    /// **fail-open** — an item whose library can't be determined stays visible.
    /// For merged cross-server cards each server's own library lives on its
    /// `MediaSourceRef.libraryID`; this field holds the primary source's.
    public var libraryID: String?

    /// Every account this item can be played from, primary first. Derived from
    /// the richer `sources` when the cross-server merge populated them (so the
    /// order matches the server picker), falling back to the legacy
    /// `sourceAccountID` + `additionalSourceAccountIDs` for un-merged items and
    /// older cached JSON.
    public var allSourceAccountIDs: [String] {
        if !sources.isEmpty {
            var seen = Set<String>()
            return sources.compactMap { seen.insert($0.accountID).inserted ? $0.accountID : nil }
        }
        return (sourceAccountID.map { [$0] } ?? []) + additionalSourceAccountIDs
    }

    /// The selectable media sources ("versions") for this title — e.g. a 4K HDR
    /// remux beside a 1080p web-dl. Populated **only** on the detail fetch (rows
    /// and cards leave it empty); zero or one entry means there's nothing to
    /// choose, so no picker is shown. Encoded with a back-compatible default so
    /// older cached `MediaItem` JSON (written before versions existed) still
    /// decodes.
    public var versions: [MediaVersion]

    /// Explicit provider edition/cut. Unlike file versions this survives a
    /// single-file list response (Plex editions are separate ratingKeys).
    public var edition: String?

    /// Presentation provenance, not source count: an aggregated title card is
    /// generic even when only one server's representative has loaded so far.
    public var isMergedTitle: Bool

    /// The independently listed edition the viewer opened. Per-open intent,
    /// excluded from caches like the explicit playback selections below.
    public var editionOpeningSource: MediaItemSourceIdentity?

    /// Whether the user has favourited / watchlisted this item on its server
    /// (Jellyfin `UserData.IsFavorite`). Drives the add-vs-remove choice for the
    /// Watchlist action and the Home Watchlist row. Back-compatible default
    /// `false` for older cached JSON.
    public var isFavorite: Bool

    /// Saving an episode or season saves its show on the same account.
    public var watchlistSubject: MediaItem {
        guard kind == .episode || kind == .season, let seriesID else { return self }
        return MediaItem(id: seriesID, title: parentTitle ?? title, kind: .series, sourceAccountID: sourceAccountID)
    }

    /// The media-source id the user picked in the version picker, threaded into
    /// playback so `Play` targets the chosen file. **Transient UI state** — it is
    /// deliberately excluded from `Codable`/persistence (it's a per-play choice,
    /// not a property of the title) but kept in `Equatable`/`Hashable` so a
    /// re-stamped item triggers a fresh play request. `nil` means "use the
    /// provider/server default source".
    public var selectedVersionID: String?

    /// One-play intent, excluded from persisted media metadata.
    public var discPlaybackOverride: DiscPlaybackBehavior? = nil
    public var externalPlayerOverride: ExternalPlayer? = nil

    /// Every server that holds this same title, captured by the cross-server
    /// merge (``MediaItemMerger``). Primary source first (it backs this card's
    /// id/artwork), then the de-duplicated alternates. Each ref carries **that
    /// server's** own item id, versions and watch-state, so playback, the server
    /// picker, watch-state fan-out and the unified-state fold can address the
    /// right file on the right server. Empty for non-merged items (a single
    /// server's own result), so it never bloats ordinary rows. Encoded with a
    /// back-compatible default so older cached JSON still decodes.
    public var sources: [MediaSourceRef]

    /// Exact source identities rejected by loaded evidence. Sparse cached
    /// membership must not restore these peers in detail or watch actions.
    public var rejectedSourceIDs: Set<String>

    /// When the title was last played on the source server, used as the
    /// most-recent-wins tiebreaker when folding watch-state across servers (and
    /// to order Continue Watching). `nil` when the provider doesn't report it.
    public var lastPlayedAt: Date?

    /// The account/server the user picked in the **server picker** for this play,
    /// threaded into playback so `Play` targets the chosen server's copy.
    /// **Transient UI state** — like `selectedVersionID` it is excluded from
    /// `Codable`/persistence (it's a per-play choice, not a property of the
    /// title) but kept in `Equatable`/`Hashable` so a re-stamped item triggers a
    /// fresh play request. `nil` means "use the primary source".
    public var selectedSourceAccountID: String?

    /// Whether ``selectedSourceAccountID`` reflects a **deliberate user choice**
    /// (the server picker, or a version pick that names its own server) rather
    /// than an auto-computed default. **Transient UI state** — excluded from
    /// `Codable` like the other per-play selections, but kept in
    /// `Equatable`/`Hashable`.
    ///
    /// The best-source play router (`bestSourcePlayItem`) uses this to decide
    /// whether it may re-select a better (more-local) server using *live*
    /// locality: an explicit pick is always honored, but an auto-default is
    /// re-evaluated against the reachable-right-now locality so a title opened
    /// from a remote/Tailscale library still plays from a same-LAN copy when one
    /// exists. `false` for every non-picked item (Home / Search / auto default).
    public var explicitSourceSelection: Bool
    /// Transient proof of a manual file choice. For a single-file edition, the
    /// account and item identify the file without a provider media-source ID.
    public var explicitVersionSelection: Bool = false
    public init(
        id: String,
        title: String,  // l10n:content — media title (server/provider content)
        originalTitle: String? = nil,
        originalLanguage: String? = nil,
        seriesStatus: MediaSeriesStatus? = nil,
        catalogSeasonCount: Int? = nil,
        catalogEpisodeCount: Int? = nil,
        kind: MediaItemKind,
        isTrailer: Bool = false,
        isExtra: Bool = false,
        isPersonalVideo: Bool = false,
        watchlistAliasID: MediaAliasID? = nil,
        watchlistAddedAt: Date? = nil,
        fileBrowserContainerID: String? = nil,
        overview: String? = nil,
        parentTitle: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        episodeNumberEnd: Int? = nil,
        episodeOrdering: EpisodeOrdering? = nil,
        productionYear: Int? = nil,
        releaseDate: Date? = nil,
        officialRating: String? = nil,
        familyGuidance: FamilyGuidanceSummary? = nil,
        genres: [String] = [],
        people: [MediaPerson] = [],
        studios: [String] = [],
        tags: [String] = [],
        taglines: [String] = [],
        seriesID: String? = nil,
        seasonID: String? = nil,
        runtime: TimeInterval? = nil,
        resumePosition: TimeInterval? = nil,
        playedPercentage: Double? = nil,
        unwatchedEpisodeCount: Int? = nil,
        isPlayed: Bool = false,
        hasBeenPlayed: Bool? = nil,
        posterURL: URL? = nil,
        primaryImageAspectRatio: Double? = nil,
        seriesPosterURL: URL? = nil,
        backdropURL: URL? = nil,
        heroBackdropURL: URL? = nil,
        fallbackArtworkURL: URL? = nil,
        logoURL: URL? = nil,
        ratings: [ExternalRating] = [],
        usesProviderRatings: Bool = false,
        providerIDs: [String: String] = [:],
        discoverySources: [HeroDiscoverySource] = [],
        discoveryURLs: [String: URL] = [:],
        allowsTitleBasedMetadataMatching: Bool = true,
        metadataProvenance: MetadataProvenance = MetadataProvenance(),
        artworkSelections: [ArtworkSelection] = [],
        availability: MediaAvailabilityStatus? = nil,
        locallyValidatedPlayableSource: Bool = true,
        downloadProgress: Double? = nil,
        hasRequestDownloadActivity: Bool? = nil,
        mediaInfo: MediaSourceMetadata? = nil,
        sourceAccountID: String? = nil,
        artworkSourceAccountID: String? = nil,
        artworkSourceAccountIDsByURL: [String: String] = [:],
        additionalSourceAccountIDs: [String] = [],
        libraryID: String? = nil,
        edition: String? = nil,
        isMergedTitle: Bool = false,
        versions: [MediaVersion] = [],
        isFavorite: Bool = false,
        selectedVersionID: String? = nil,
        sources: [MediaSourceRef] = [],
        rejectedSourceIDs: Set<String> = [],
        lastPlayedAt: Date? = nil,
        selectedSourceAccountID: String? = nil,
        explicitSourceSelection: Bool = false,
        scheduledAirDate: Date? = nil,
        scheduledAirDateHasTime: Bool = false,
        showsScheduledReleaseTime: Bool = false,
        librarySortValues: LibrarySortValues? = nil
    ) {
        self.scheduledAirDate = scheduledAirDate
        self.scheduledAirDateHasTime = scheduledAirDateHasTime
        self.showsScheduledReleaseTime = showsScheduledReleaseTime
        self.id = id
        self.watchlistAliasID = watchlistAliasID
        self.watchlistAddedAt = watchlistAddedAt
        self.fileBrowserContainerID = fileBrowserContainerID
        self.title = title
        self.originalTitle = originalTitle
        self.originalLanguage = originalLanguage
        self.seriesStatus = seriesStatus
        self.catalogSeasonCount = catalogSeasonCount
        self.catalogEpisodeCount = catalogEpisodeCount
        self.kind = kind
        self.isTrailer = isTrailer
        self.isExtra = isExtra || isTrailer
        self.isPersonalVideo = isPersonalVideo
        self.overview = overview
        self.parentTitle = parentTitle
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.episodeNumberEnd = episodeNumberEnd
        self.episodeOrdering = episodeOrdering
        self.productionYear = productionYear
        self.releaseDate = releaseDate
        self.librarySortValues = librarySortValues
        self.officialRating = officialRating
        self.familyGuidance = familyGuidance
        self.genres = genres
        self.people = people
        self.studios = studios
        self.tags = tags
        self.taglines = taglines
        self.seriesID = seriesID
        self.seasonID = seasonID
        self.runtime = runtime
        self.resumePosition = resumePosition
        self.playedPercentage = playedPercentage
        self.unwatchedEpisodeCount = unwatchedEpisodeCount
        self.isPlayed = isPlayed
        self.hasBeenPlayed = hasBeenPlayed ?? isPlayed
        self.posterURL = posterURL
        self.primaryImageAspectRatio = primaryImageAspectRatio
        self.seriesPosterURL = seriesPosterURL
        self.backdropURL = backdropURL
        self.heroBackdropURL = heroBackdropURL
        self.fallbackArtworkURL = fallbackArtworkURL
        self.logoURL = logoURL
        self.ratings = ratings
        self.usesProviderRatings = usesProviderRatings
        self.providerIDs = providerIDs
        self.discoverySources = HeroDiscoverySource.normalized(discoverySources)
        self.discoveryURLs = HeroDiscoverySource.validatedURLs(discoveryURLs)
        self.allowsTitleBasedMetadataMatching = allowsTitleBasedMetadataMatching && !isPersonalVideo
        self.metadataProvenance = metadataProvenance
        self.artworkSelections = artworkSelections
        self.availability = availability
        self.locallyValidatedPlayableSource = locallyValidatedPlayableSource
        self.downloadProgress = downloadProgress
        self.hasRequestDownloadActivity = hasRequestDownloadActivity
        self.mediaInfo = mediaInfo
        self.sourceAccountID = sourceAccountID
        self.artworkSourceAccountIDsByURL = artworkSourceAccountIDsByURL
        self.additionalSourceAccountIDs = additionalSourceAccountIDs
        self.libraryID = libraryID
        self.edition = edition
        self.isMergedTitle = isMergedTitle
        self.editionOpeningSource = nil
        self.versions = versions
        self.isFavorite = isFavorite
        self.selectedVersionID = selectedVersionID
        self.sources = sources
        self.rejectedSourceIDs = rejectedSourceIDs
        self.lastPlayedAt = lastPlayedAt
        self.selectedSourceAccountID = selectedSourceAccountID
        self.explicitSourceSelection = explicitSourceSelection
        if let artworkSourceAccountID {
            recordArtworkSource(
                accountID: artworkSourceAccountID,
                for: remoteArtworkURLs
            )
        } else if let sourceAccountID {
            recordArtworkSource(
                accountID: sourceAccountID,
                for: remoteArtworkURLs
            )
        }
    }

    /// Persisted keys. `selectedVersionID` is intentionally omitted so it is
    /// never encoded or decoded — it is transient per-play UI state, not a fact
    /// about the title. Listing the keys explicitly keeps `Encodable` synthesis
    /// in sync with the custom `init(from:)` below.
    private enum CodingKeys: String, CodingKey {
        case id, watchlistAliasID, title, kind, overview, parentTitle, seasonNumber, episodeNumber, episodeNumberEnd, episodeOrdering
        case watchlistAddedAt
        case fileBrowserContainerID, artworkLookupSubject
        case originalTitle, seriesSynopsis
        case originalLanguage, seriesStatus, catalogSeasonCount, catalogEpisodeCount
        case isTrailer
        case isExtra
        case isPersonalVideo
        case productionYear, releaseDate, officialRating, genres, people, studios, tags, taglines
        case librarySortValues
        case familyGuidance
        case seriesID, seasonID, runtime, resumePosition, playedPercentage, unwatchedEpisodeCount, isPlayed, hasBeenPlayed
        case isServerWatchHistoryMember
        case posterURL, primaryImageAspectRatio, seriesPosterURL, backdropURL, heroBackdropURL
        case fallbackArtworkURL, logoURL, ratings, providerIDs, metadataProvenance
        case usesProviderRatings
        case discoverySources
        case discoveryURLs
        case allowsTitleBasedMetadataMatching
        case artworkSelections, mediaInfo, filePresentationEvidence
        case availability, locallyValidatedPlayableSource
        case downloadProgress, hasRequestDownloadActivity
        case sourceAccountID, artworkSourceAccountIDsByURL, artworkMetadataSourcesByURL
        case additionalSourceAccountIDs, versions, edition, isMergedTitle, isFavorite
        case sources, rejectedSourceIDs, lastPlayedAt, libraryID
        case scheduledAirDate, scheduledAirDateHasTime, showsScheduledReleaseTime
    }

    /// Custom decoding so `additionalSourceAccountIDs` (added after items were
    /// first persisted/cached) defaults to empty when absent, keeping older
    /// encoded `MediaItem`s decodable. Encoding stays synthesized.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        watchlistAliasID = try container.decodeIfPresent(
            MediaAliasID.self,
            forKey: .watchlistAliasID
        )
        watchlistAddedAt = try container.decodeIfPresent(Date.self, forKey: .watchlistAddedAt)
        fileBrowserContainerID = try container.decodeIfPresent(
            String.self,
            forKey: .fileBrowserContainerID
        )
        title = try container.decode(String.self, forKey: .title)
        originalTitle = try container.decodeIfPresent(String.self, forKey: .originalTitle)
        originalLanguage = try container.decodeIfPresent(String.self, forKey: .originalLanguage)
        seriesStatus = try container.decodeIfPresent(String.self, forKey: .seriesStatus)
            .flatMap(MediaSeriesStatus.init(rawValue:))
        catalogSeasonCount = try container.decodeIfPresent(Int.self, forKey: .catalogSeasonCount)
        catalogEpisodeCount = try container.decodeIfPresent(Int.self, forKey: .catalogEpisodeCount)
        kind = try container.decode(MediaItemKind.self, forKey: .kind)
        isTrailer = try container.decodeIfPresent(Bool.self, forKey: .isTrailer) ?? false
        isExtra = (try container.decodeIfPresent(Bool.self, forKey: .isExtra) ?? false) || isTrailer
        isPersonalVideo = try container.decodeIfPresent(Bool.self, forKey: .isPersonalVideo) ?? false
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        seriesSynopsis = try container.decodeIfPresent(MediaSeriesSynopsis.self, forKey: .seriesSynopsis)
        parentTitle = try container.decodeIfPresent(String.self, forKey: .parentTitle)
        seasonNumber = try container.decodeIfPresent(Int.self, forKey: .seasonNumber)
        episodeNumber = try container.decodeIfPresent(Int.self, forKey: .episodeNumber)
        episodeNumberEnd = try container.decodeIfPresent(Int.self, forKey: .episodeNumberEnd)
        episodeOrdering = try container.decodeIfPresent(String.self, forKey: .episodeOrdering)
            .map { EpisodeOrdering(rawValue: $0) ?? .unknown }
        productionYear = try container.decodeIfPresent(Int.self, forKey: .productionYear)
        releaseDate = try container.decodeIfPresent(Date.self, forKey: .releaseDate)
        librarySortValues = try container.decodeIfPresent(LibrarySortValues.self, forKey: .librarySortValues)
        officialRating = try container.decodeIfPresent(String.self, forKey: .officialRating)
        familyGuidance = try container.decodeIfPresent(FamilyGuidanceSummary.self, forKey: .familyGuidance)
        genres = try container.decodeIfPresent([String].self, forKey: .genres) ?? []
        people = try container.decodeIfPresent([MediaPerson].self, forKey: .people) ?? []
        studios = try container.decodeIfPresent([String].self, forKey: .studios) ?? []
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        taglines = try container.decodeIfPresent([String].self, forKey: .taglines) ?? []
        seriesID = try container.decodeIfPresent(String.self, forKey: .seriesID)
        seasonID = try container.decodeIfPresent(String.self, forKey: .seasonID)
        runtime = try container.decodeIfPresent(TimeInterval.self, forKey: .runtime)
        resumePosition = try container.decodeIfPresent(TimeInterval.self, forKey: .resumePosition)
        isServerWatchHistoryMember = try container.decodeIfPresent(Bool.self, forKey: .isServerWatchHistoryMember) ?? false
        playedPercentage = try container.decodeIfPresent(Double.self, forKey: .playedPercentage)
        unwatchedEpisodeCount = try container.decodeIfPresent(Int.self, forKey: .unwatchedEpisodeCount)
        isPlayed = try container.decodeIfPresent(Bool.self, forKey: .isPlayed) ?? false
        hasBeenPlayed = try container.decodeIfPresent(Bool.self, forKey: .hasBeenPlayed) ?? isPlayed
        posterURL = try container.decodeIfPresent(URL.self, forKey: .posterURL)
        primaryImageAspectRatio = try container.decodeIfPresent(Double.self, forKey: .primaryImageAspectRatio)
        seriesPosterURL = try container.decodeIfPresent(URL.self, forKey: .seriesPosterURL)
        backdropURL = try container.decodeIfPresent(URL.self, forKey: .backdropURL)
        heroBackdropURL = try container.decodeIfPresent(URL.self, forKey: .heroBackdropURL)
        fallbackArtworkURL = try container.decodeIfPresent(URL.self, forKey: .fallbackArtworkURL)
        logoURL = try container.decodeIfPresent(URL.self, forKey: .logoURL)
        ratings = try container.decodeIfPresent([ExternalRating].self, forKey: .ratings) ?? []
        ratings.removeAll { $0.providerDisplay?.sourceID == RatingServiceSource.retiredAverageID }
        usesProviderRatings = try container.decodeIfPresent(Bool.self, forKey: .usesProviderRatings) ?? false
        providerIDs = try container.decodeIfPresent([String: String].self, forKey: .providerIDs) ?? [:]
        discoverySources = HeroDiscoverySource.normalized(
            (try container.decodeIfPresent([String].self, forKey: .discoverySources) ?? [])
                .compactMap(HeroDiscoverySource.init(rawValue:))
        )
        discoveryURLs = HeroDiscoverySource.validatedURLs(
            try container.decodeIfPresent([String: URL].self, forKey: .discoveryURLs) ?? [:]
        )
        allowsTitleBasedMetadataMatching = try container.decodeIfPresent(
            Bool.self,
            forKey: .allowsTitleBasedMetadataMatching
        ) ?? true
        // Home snapshots written before anime title-search validation may carry
        // the same poisoned ids as the durable alias ledger. Repair both stores:
        // cleaning only the ledger still leaves an offline/first-frame card able
        // to classify itself as the wrong anime and ask for its poster.
        let repairedLegacyAnimeContamination: Bool
        if LegacyAnimeIdentityRepair.containsAnimeIDs(in: providerIDs),
           let repairedYear = LegacyAnimeIdentityRepair.expectedYear(
               providerIDs: providerIDs,
               kind: kind
           ) {
            repairedLegacyAnimeContamination = true
            providerIDs.removeProviderIDs(
                in: LegacyAnimeIdentityRepair.animeNamespaces
            )
            // Episodes and seasons often carry their series' external ids, but
            // their production date belongs to the child. Remove inherited bad
            // anime ids there too; never turn a 2024 episode into a 2021 one.
            if kind == .movie || kind == .series {
                productionYear = repairedYear
            }
        } else {
            repairedLegacyAnimeContamination = false
        }
        metadataProvenance = (try? container.decodeIfPresent(
            MetadataProvenance.self,
            forKey: .metadataProvenance
        )) ?? MetadataProvenance()
        artworkSelections = (try? container.decodeIfPresent(
            [ArtworkSelection].self,
            forKey: .artworkSelections
        )) ?? []
        availability = try container.decodeIfPresent(MediaAvailabilityStatus.self, forKey: .availability)
        if let persistedValidation = try container.decodeIfPresent(
            Bool.self,
            forKey: .locallyValidatedPlayableSource
        ) {
            locallyValidatedPlayableSource = persistedValidation
        } else {
            // Backward-compatible cache migration. PMS ratingKeys are numeric;
            // global Discover ids are the PlexGuid tail or a letter-bearing hex
            // token. Never infer ownership from the account tag itself.
            let guidTail = providerIDs["PlexGuid"]?
                .split(separator: "/").last.map(String.init)
            let isBareDiscoverID = id.allSatisfy(\.isHexDigit)
                && id.contains(where: \.isLetter)
            locallyValidatedPlayableSource =
                !(guidTail == id || (guidTail != nil && isBareDiscoverID))
        }
        downloadProgress = try container.decodeIfPresent(Double.self, forKey: .downloadProgress)
        hasRequestDownloadActivity = try container.decodeIfPresent(Bool.self, forKey: .hasRequestDownloadActivity)
        mediaInfo = try container.decodeIfPresent(MediaSourceMetadata.self, forKey: .mediaInfo)
        filePresentationEvidence = try container.decodeIfPresent(FilePresentationEvidence.self, forKey: .filePresentationEvidence)
        sourceAccountID = try container.decodeIfPresent(String.self, forKey: .sourceAccountID)
        artworkLookupSubject = try container.decodeIfPresent(ArtworkLookupSubject.self, forKey: .artworkLookupSubject)
        artworkSourceAccountIDsByURL = try container.decodeIfPresent(
            [String: String].self,
            forKey: .artworkSourceAccountIDsByURL
        ) ?? [:]
        artworkMetadataSourcesByURL = try container.decodeIfPresent(
            [String: MetadataSource].self,
            forKey: .artworkMetadataSourcesByURL
        ) ?? [:]
        additionalSourceAccountIDs = try container.decodeIfPresent([String].self, forKey: .additionalSourceAccountIDs) ?? []
        scheduledAirDate = try container.decodeIfPresent(Date.self, forKey: .scheduledAirDate)
        scheduledAirDateHasTime = try container.decodeIfPresent(Bool.self, forKey: .scheduledAirDateHasTime) ?? false
        showsScheduledReleaseTime =
            try container.decodeIfPresent(Bool.self, forKey: .showsScheduledReleaseTime) ?? false
        libraryID = try container.decodeIfPresent(String.self, forKey: .libraryID)
        versions = try container.decodeIfPresent([MediaVersion].self, forKey: .versions) ?? []
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        sources = try container.decodeIfPresent([MediaSourceRef].self, forKey: .sources) ?? []
        rejectedSourceIDs = try container.decodeIfPresent(Set<String>.self, forKey: .rejectedSourceIDs) ?? []
        edition = try container.decodeIfPresent(String.self, forKey: .edition)
        isMergedTitle = try container.decodeIfPresent(Bool.self, forKey: .isMergedTitle)
            ?? (sources.count > 1)
        editionOpeningSource = nil
        lastPlayedAt = try container.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
        selectedVersionID = nil
        selectedSourceAccountID = nil
        explicitSourceSelection = false
        if repairedLegacyAnimeContamination {
            // The bad anime image was an async fallback selected because these
            // poisoned IDs misclassified a mainstream title. The snapshot's own
            // server artwork is independent and often correct; discarding it
            // forces the card to resolve another fallback after launch, producing
            // the exact poster swap this migration exists to stop.
            ratings.removeAll { $0.source == .anilist }
            if metadataProvenance[.ratings]?.source == .anilist {
                metadataProvenance[.ratings] = nil
            }
        }
    }

    /// Library candidates only. Persisted external URLs resolve through the
    /// metadata provider chain, rather than masquerading as server artwork.
    /// Library-first heroes restore the server-selected backdrop or primary sidecar.
    public func artworkReferences(
        for placement: ArtworkPlacement,
        preferringLibrarySelection: Bool = false
    ) -> [ArtworkReference] {
        var references = artworkSelections
            .first(where: { $0.placement == placement })?
            .references ?? []
        let legacy = legacyArtworkURLs(for: placement)
            .filter { metadataArtworkSource(for: $0) == nil }
            .map(ArtworkReference.remote)
        references = libraryArtworkReferences(references)
        if placement == .homeHero || placement == .detailBackdrop {
            if preferringLibrarySelection {
                // Home keeps the primary sidecar; Details may have been reordered
                // for variety. Server URL fields retain the server-selected image.
                let primaryLocal = artworkSelections.first { $0.placement == .homeHero }?
                    .references.filter { if case .networkFile = $0 { true } else { false } } ?? []
                let local = references.filter { if case .networkFile = $0 { true } else { false } }
                references = primaryLocal + local + legacy + references
            }
            references = references.filter { reference in
                guard case .networkFile(let network) = reference else { return true }
                guard let dimensions = network.dimensions else { return false }
                return dimensions.aspectRatio <= 3
            }
        }
        references.append(contentsOf: legacy)
        if placement == .landscapeCard {
            references = references.filter {
                guard case .networkFile(let file) = $0 else { return true }
                guard let dimensions = file.dimensions else { return false }
                return (4.0 / 3.0...3).contains(dimensions.aspectRatio)
            }
        }
        var seen = Set<ArtworkReference>()
        return references.filter { seen.insert($0).inserted }
    }

    public var artworkLookupItem: MediaItem {
        guard kind == .folder, let subject = artworkLookupSubject, subject.isSupported else { return self }
        var copy = self
        copy.artworkLookupSubject = nil
        copy.id = subject.id
        copy.kind = subject.kind
        copy.title = subject.title
        copy.parentTitle = subject.parentTitle
        copy.productionYear = subject.productionYear
        copy.seasonNumber = subject.seasonNumber
        copy.episodeNumber = subject.episodeNumber
        copy.seriesID = subject.seriesID
        copy.providerIDs = subject.providerIDs
        copy.genres = subject.genres
        copy.tags = subject.tags
        copy.allowsTitleBasedMetadataMatching = subject.allowsTitleBasedMetadataMatching
        return copy
    }

    public var supportsExternalArtworkLookup: Bool {
        guard !isPersonalVideo else { return false }
        return switch kind {
        case .folder: artworkLookupSubject?.isSupported == true
        case .mixedLibrary, .collection, .unknown: false
        default: true
        }
    }

    package mutating func fillMissingSeriesArtwork(from series: MediaItem) {
        guard kind == .episode, series.kind == .series, seriesID == series.id else { return }
        if seriesPosterURL == nil { seriesPosterURL = series.libraryArtworkURL(series.posterURL) }
        if fallbackArtworkURL == nil { fallbackArtworkURL = series.libraryArtworkURL(series.backdropURL) }
        if logoURL == nil { logoURL = series.libraryArtworkURL(series.logoURL) }
    }

    /// Series-only artwork for episode cards and system playback surfaces.
    /// The generic series-poster ladder also contains the episode's own still,
    /// which must not leak into a surface promising spoiler-safe show artwork.
    public func seriesArtworkReferences(prefersPortrait: Bool = false) -> [ArtworkReference] {
        let local = artworkSelections
            .first(where: { $0.placement == .seriesPoster })?
            .references ?? []
        let urls = prefersPortrait
            ? [seriesPosterURL, fallbackArtworkURL]
            : [fallbackArtworkURL, seriesPosterURL]
        let remote = urls.compactMap(libraryArtworkURL).map(ArtworkReference.remote)
        // A share's URL fields can contain external enrichment. Its actual
        // sidecar must precede those URLs, even on landscape, series-only surfaces.
        let sidecars = local.filter { if case .networkFile = $0 { true } else { false } }
        let ordered = prefersPortrait ? local + remote : sidecars + remote + local
        var seen = Set<ArtworkReference>()
        return libraryArtworkReferences(ordered).filter { seen.insert($0).inserted }
    }

    /// Featured cards draw their own title over the picture. Landscape cards
    /// can already have a wordmark baked into the image.
    package func featuredArtworkReferences(spoilers: SpoilerSettings, includePoster: Bool = false) -> [ArtworkReference] {
        guard !spoilers.shouldHideThumbnail(for: self) else { return protectedSeriesArtworkReferences() }
        return artworkReferences(for: .homeHero) + (includePoster ? artworkReferences(for: .poster) : [])
    }

    package func protectedSeriesArtworkReferences(prefersPortrait: Bool = false) -> [ArtworkReference] {
        excludingEpisodeStills(from: seriesArtworkReferences(prefersPortrait: prefersPortrait))
    }

    /// A server can publish another size of the same episode frame as parent art.
    /// Compare resource identities without changing the URLs used to load images.
    package func excludingEpisodeStills(from references: [ArtworkReference]) -> [ArtworkReference] {
        guard kind == .episode, !references.isEmpty else { return references }
        func resource(_ url: URL?) -> URL? {
            guard let url, url.query != nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let query = parts.queryItems else { return url }
            let remaining = query.filter { !["width", "height", "maxwidth", "maxheight", "size"].contains($0.name.lowercased()) }
            parts.queryItems = remaining.isEmpty ? nil : remaining
            return parts.url ?? url
        }
        let still = resource(posterURL)
        let backdrop = resource(backdropURL)
        let hero = resource(heroBackdropURL)
        return references.filter { reference in
            guard case .remote(let candidate) = reference else { return true }
            guard let identity = resource(candidate), identity != still else { return false }
            // Plex publishes its series fallback as both the parent artwork and the episode backdrop.
            return candidate == fallbackArtworkURL || (identity != backdrop && identity != hero)
        }
    }

    public func libraryArtworkURL(_ url: URL?) -> URL? {
        guard let url, metadataArtworkSource(for: url) == nil else { return nil }
        return url
    }

    public func libraryArtworkReferences(_ references: [ArtworkReference]) -> [ArtworkReference] {
        references.filter {
            guard case .remote(let url) = $0 else { return true }
            return metadataArtworkSource(for: url) == nil
        }
    }

    /// Cached external candidates retain their source so disabling or reordering
    /// providers applies even when the share catalog already holds an image.
    public func metadataArtworkURLs(for placement: ArtworkPlacement) -> [SourcedValue<URL>] {
        let explicit: [URL] = artworkSelections.first { $0.placement == placement }?.references.compactMap {
            if case .remote(let url) = $0 { return url }
            return nil
        } ?? []
        var seen = Set<URL>()
        return (explicit + legacyArtworkURLs(for: placement)).filter { seen.insert($0).inserted }.compactMap { url in
            metadataArtworkSource(for: url).map { SourcedValue(value: url, source: $0) }
        }
    }

    public func artworkMetadataSource(for url: URL) -> MetadataSource? {
        if !artworkMetadataSourcesByURL.isEmpty,
           let source = artworkMetadataSourcesByURL[SyncURLSanitizer.sanitize(url).absoluteString] {
            return source
        }
        guard !metadataProvenance.isEmpty else { return nil }
        let fields: [(URL?, MetadataField)] = [
            (posterURL, .posterURL), (seriesPosterURL, .posterURL),
            (backdropURL, .backdropURL), (heroBackdropURL, .backdropURL),
            (fallbackArtworkURL, .backdropURL), (logoURL, .logoURL)
        ]
        return fields.compactMap { candidate, field -> MetadataSource? in
            candidate == url ? metadataProvenance[field]?.source : nil
        }.first
    }

    public mutating func recordArtworkMetadataSource(_ source: MetadataSource, for url: URL) {
        artworkMetadataSourcesByURL[SyncURLSanitizer.sanitize(url).absoluteString] = source
    }

    private func metadataArtworkSource(for url: URL) -> MetadataSource? {
        let librarySources: Set<MetadataSource> = [
            .server, .localNFO, .localArtwork, .embedded, .filename, .generated
        ]
        guard let source = artworkMetadataSource(for: url), !librarySources.contains(source) else { return nil }
        return source
    }

    private func legacyArtworkURLs(for placement: ArtworkPlacement) -> [URL] {
        switch placement {
        case .homeHero:
            return [heroBackdropURL, backdropURL, fallbackArtworkURL].compactMap { $0 }
        case .detailBackdrop:
            // The parent backdrop is the last rung, and only when it isn't the
            // poster.
            //
            // Previously this ladder stopped at the item's own two URLs, which for
            // an episode-seeded series page is nothing at all: a Jellyfin episode
            // carries Primary/Thumb, not backdrops. The hero therefore opened EMPTY
            // and waited on an asynchronous router lookup before it could draw
            // anything — the blank hero, and a good part of why opening a show
            // feels slow. `fallbackArtworkURL` already holds exactly the right
            // picture for that moment: the owning series' landscape backdrop
            // (Jellyfin resolves it through `SeriesId`, Plex through the parent's
            // `art`), and it is already in hand, so first paint costs no request.
            //
            // The exclusion it replaces was aimed at a real regression, and that
            // aim is kept: a discovery title opened from a cast or Related card can
            // arrive with a poster and nothing else, and painting a portrait poster
            // full-bleed — then swapping it for the real backdrop the moment
            // enrichment lands — looked like a bug on every such page. Comparing
            // against `posterURL` excludes precisely that case and nothing else,
            // rather than throwing away every parent backdrop to be rid of it.
            let parent = fallbackArtworkURL == posterURL ? nil : fallbackArtworkURL
            return [heroBackdropURL, backdropURL, parent].compactMap { $0 }
        case .poster:
            return [posterURL, fallbackArtworkURL].compactMap { $0 }
        case .seriesPoster:
            return [seriesPosterURL, posterURL, fallbackArtworkURL].compactMap { $0 }
        case .logo:
            return [logoURL].compactMap { $0 }
        case .episodeThumbnail:
            return [posterURL, backdropURL].compactMap { $0 }
        case .seasonPoster:
            return [posterURL, seriesPosterURL].compactMap { $0 }
        case .seasonBanner, .banner:
            return []
        default:
            return []
        }
    }

    /// Untagged rows are valid only at the boundary of a known provider read.
    package func belongsToHomeAccounts(_ ids: Set<String>, allowingUntagged: Bool = false) -> Bool {
        (sourceAccountID.map(ids.contains) ?? allowingUntagged)
            && (selectedSourceAccountID.map(ids.contains) ?? true)
            && additionalSourceAccountIDs.allSatisfy(ids.contains)
            && sources.allSatisfy { ids.contains($0.accountID) }
            && artworkSourceAccountIDsByURL.values.allSatisfy(ids.contains)
            && versions.allSatisfy { $0.sourceAccountID.map(ids.contains) ?? true }
    }

    /// Returns a copy of this item tagged as belonging to `accountID`, used by the
    /// aggregator to stamp merged rows with their owning account.
    public func taggingSource(_ accountID: String) -> MediaItem {
        var copy = self
        if let sourceAccountID, sourceAccountID != accountID {
            copy.isServerWatchHistoryMember = false
            copy.usesPlaybackOriginForHistory = false
        }
        copy.sourceAccountID = accountID
        copy.recordArtworkSource(
            accountID: accountID,
            for: copy.remoteArtworkURLs
        )
        return copy
    }

    public func artworkSourceAccountID(for url: URL) -> String? {
        artworkSourceAccountIDsByURL[
            SyncURLSanitizer.sanitize(url).absoluteString
        ]
    }

    public mutating func recordArtworkSource(
        accountID: String,
        for urls: some Sequence<URL>
    ) {
        for url in urls {
            artworkSourceAccountIDsByURL[
                SyncURLSanitizer.sanitize(url).absoluteString
            ] = accountID
        }
    }

    public func taggingArtworkSource(_ accountID: String) -> MediaItem {
        var copy = self
        copy.recordArtworkSource(
            accountID: accountID,
            for: copy.remoteArtworkURLs
        )
        return copy
    }

    var remoteArtworkURLs: [URL] {
        let direct = [
            posterURL,
            seriesPosterURL,
            backdropURL,
            heroBackdropURL,
            fallbackArtworkURL,
            logoURL
        ].compactMap { $0 }
        let selected = artworkSelections.flatMap(\.references).compactMap {
            reference -> URL? in
            guard case .remote(let url) = reference else { return nil }
            return url
        }
        return direct + selected + people.compactMap(\.imageURL)
    }

    /// Returns a copy of this item stamped with the provider-local `libraryID`
    /// it was fetched from, so Home-visibility can map it back to an
    /// `AggregatedLibrary.key`. Providers/aggregators call this when (and only
    /// when) they can positively attribute the owning library; leaving it unset
    /// keeps the item fail-open (always visible).
    public func taggingLibrary(_ libraryID: String?) -> MediaItem {
        guard let libraryID else { return self }
        var copy = self
        copy.libraryID = libraryID
        return copy
    }

    /// The `AggregatedLibrary.key`s (`"accountID:libraryID"`) this item can be
    /// attributed to, used by Home-visibility filtering.
    ///
    /// For a single-server item this is at most one key (its
    /// `sourceAccountID` + `libraryID`). For a merged cross-server card it is the
    /// union over every `MediaSourceRef` that carries a `libraryID`, so the
    /// "visible if ANY contributing library is visible" rule can be applied.
    /// Returns an **empty** set when no library can be determined — callers
    /// treat that as fail-open (visible).
    public var homeVisibilityLibraryKeys: Set<String> {
        var keys = Set<String>()
        for source in sources {
            if let libraryID = source.libraryID {
                keys.insert("\(source.accountID):\(libraryID)")
            }
        }
        if let libraryID, let accountID = sourceAccountID {
            keys.insert("\(accountID):\(libraryID)")
        }
        return keys
    }

    /// Whether this item should appear on Home given `isLibraryVisible`, which is
    /// asked about each `AggregatedLibrary.key` the item belongs to.
    ///
    /// Rules: **fail-open** when the item carries no resolvable library
    /// provenance (empty key set ⇒ visible); otherwise visible when **any** of
    /// its contributing libraries is visible (so a merged card surfacing a hidden
    /// and a visible server still shows).
    /// Deliberately does NOT go through `homeVisibilityLibraryKeys`.
    ///
    /// That getter allocates a `Set<String>` and interpolates a key per source,
    /// and this is called for every item of every Home row from inside
    /// `HomeView.body` — so it ran on every render pass, over the whole library.
    /// On device it blew the 10-second scene-update watchdog, with the profile
    /// naming `homeVisibilityLibraryKeys.getter` directly.
    ///
    /// Walking the sources instead costs one interpolation per source *until the
    /// first visible one*, and no allocation at all. Almost every item is
    /// visible, so in practice it stops at the first key. The key set remains as
    /// the readable definition of the rule, and the two are held together by
    /// `HomeLibraryProvenanceTests`.
    public func isVisibleOnHome(isLibraryVisible: (String) -> Bool) -> Bool {
        var hasAnyKey = false
        for source in sources {
            guard let libraryID = source.libraryID else { continue }
            hasAnyKey = true
            if isLibraryVisible("\(source.accountID):\(libraryID)") { return true }
        }
        if let libraryID, let accountID = sourceAccountID {
            hasAnyKey = true
            if isLibraryVisible("\(accountID):\(libraryID)") { return true }
        }
        // Fail open: no resolvable provenance means nothing to hide it by.
        return !hasAnyKey
    }

    /// Returns a copy of this item with `selectedVersionID` set, so a `Play`
    /// invocation carries the user's chosen version through the existing
    /// `(MediaItem) -> Void` play closure without changing its signature.
    public func selectingVersion(_ versionID: String?) -> MediaItem {
        var copy = self
        copy.selectedVersionID = versionID
        if versionID == nil { copy.explicitVersionSelection = false }
        return copy
    }

    /// The currently-selected `MediaVersion`, resolved from `selectedVersionID`,
    /// or `nil` when nothing is explicitly selected (use the server default).
    public var selectedVersion: MediaVersion? {
        guard let selectedVersionID else { return nil }
        return versions.first { $0.id == selectedVersionID }
    }

    /// Whether a version picker should be offered: more than one selectable
    /// source exists.
    public var hasMultipleVersions: Bool { versions.count > 1 }

    /// Whether a **server** picker should be offered: the same title was merged
    /// from more than one distinct server/account.
    public var hasMultipleSources: Bool {
        Set(sources.map(\.accountID)).count > 1
    }

    /// The source ref for a given account id, or `nil` when this title isn't
    /// known on that server.
    public func source(forAccountID accountID: String) -> MediaSourceRef? {
        sources.first { $0.accountID == accountID }
    }

    /// The currently-selected source ref, resolved from `selectedSourceAccountID`
    /// (falling back to the primary source), or `nil` when no `sources` exist.
    public var selectedSource: MediaSourceRef? {
        if let selectedSourceAccountID, let match = source(forAccountID: selectedSourceAccountID) {
            return match
        }
        return sources.first
    }

    /// Returns a copy retargeted to play from `source` (and optionally a specific
    /// version on that server). The returned item's `id`, `sourceAccountID`,
    /// `versions` and watch-state are swapped to the chosen server's copy so the
    /// existing play-routing (`provider(forAccountID:)` → play `item.id` +
    /// `selectedVersionID`) targets the right file on the right server, while
    /// `sources`/identity are preserved for further switching. A no-op-safe
    /// `versionID` that isn't on the target server is dropped (server default).
    public func selectingSource(_ source: MediaSourceRef, versionID: String? = nil, explicit: Bool = false) -> MediaItem {
        // Never adopt a ref of a different kind: this rewrites `id` but keeps
        // `kind`, so retargeting an episode onto (say) its series' ref would
        // produce an "episode" holding a container id that no provider can play.
        // A `nil` kind is a legacy ref from a pre-`kind` cache — treated as
        // untyped and allowed, matching `isKindCompatible`.
        if let sourceKind = source.kind, sourceKind != kind {
            return self
        }
        var copy = self
        let sameItem = source.accountID == sourceAccountID && source.itemID == id
        if !sameItem {
            copy.isServerWatchHistoryMember = false
            copy.usesPlaybackOriginForHistory = false
        }
        copy.libraryID = sameItem ? (libraryID ?? source.libraryID) : source.libraryID
        copy.id = source.itemID
        copy.sourceAccountID = source.accountID
        copy.selectedSourceAccountID = source.accountID
        copy.locallyValidatedPlayableSource = true
        copy.explicitSourceSelection = explicit
        if copy.editionOpeningSource?.matches(copy) != true {
            copy.editionOpeningSource = nil
        }
        copy.edition = source.edition
            ?? source.versions.compactMap(\.edition).first
            ?? ((id == source.itemID && sourceAccountID == source.accountID) ? edition : nil)
        // Keep the current versions when the target source ref carries none:
        // Home / Search source refs are membership-only (versions are populated
        // live by a detail fetch, never on those refs), so overwriting with an
        // empty list here would strip a title's known versions — losing a
        // remembered per-title version preference the next time detail opens.
        if !source.versions.isEmpty {
            copy.versions = source.versions.map { version in
                var providerVersion = version
                if let id = version.playbackMediaSourceID { providerVersion.id = id }
                return providerVersion
            }
        }
        copy.resumePosition = source.resumePosition
        copy.playedPercentage = source.playedPercentage
        copy.unwatchedEpisodeCount = source.unwatchedEpisodeCount
        copy.isPlayed = source.isPlayed
        copy.hasBeenPlayed = source.hasBeenPlayed
        copy.isFavorite = source.isFavorite
        copy.lastPlayedAt = source.lastPlayedAt
        if let versionID,
           let selected = source.selectableVersions.first(where: {
               $0.id == versionID || $0.playbackMediaSourceID == versionID
           }) {
            copy.selectedVersionID = selected.playbackMediaSourceID
            copy.explicitVersionSelection = explicit
            if let metadata = selected.sourceMetadata { copy.mediaInfo = metadata }
        } else {
            copy.selectedVersionID = nil
            copy.explicitVersionSelection = false
        }
        // Keep proof of an explicit target through the later live-source router,
        // even when the identity index has not learned this physical edition yet.
        if explicit, !copy.sources.contains(where: { $0.id == source.id }) {
            var selected = source
            selected.kind = kind
            copy.sources.append(selected)
        }
        return copy
    }

    /// Builds the retargeted item the player should launch for the supplied
    /// version pick. Centralised here (instead of being private to the view)
    /// so the routing logic is unit-testable without dragging in SwiftUI.
    ///
    /// Routing rules (in priority order):
    ///  1. **Version names its own backing item** (`sourceItemID` +
    ///     `sourceAccountID`): always repoint to that item. If the matching
    ///     `MediaSourceRef` is missing from `sources` (race / snapshot lag),
    ///     synthesise a one-shot ref from the version itself — without this
    ///     fallback the wrong file would silently play.
    ///  2. **Active account has a source ref**: repoint to that server's ref,
    ///     threading the version id through for true multi-version sources.
    ///  3. **Otherwise** just record the version override on the existing item.
    public static func retargetedForPlayback(
        item: MediaItem,
        sources: [MediaSourceRef],
        activeAccountID: String?,
        versionID: String?,
        explicit: Bool = false
    ) -> MediaItem {
        var routed = routedForPlayback(item: item, sources: sources, activeAccountID: activeAccountID, versionID: versionID, explicit: explicit)
        if item.usesPlaybackOriginForHistory {
            // Routing chooses the stream, not a different resume point from the one on Home.
            routed.resumePosition = item.resumePosition
            return routed
        }
        // Resume reconciliation: whichever server backs the chosen stream, seek to
        // the cross-server FURTHEST progress so best-source routing can't rewind
        // playback to 0 when the merged card shows progress made on another server.
        return routed.reconcilingPlaybackResume(acrossSources: sources)
    }

    /// Picks the (item id, account, versions) the player should target — the pure
    /// server/version routing, without resume reconciliation (applied by the
    /// caller, ``retargetedForPlayback``).
    private static func routedForPlayback(
        item: MediaItem,
        sources: [MediaSourceRef],
        activeAccountID: String?,
        versionID: String?,
        explicit: Bool
    ) -> MediaItem {
        let compatible = MediaSourceRef.retainingKindCompatible(
            sources,
            itemKind: item.kind,
            selfIDs: Set([item.sourceAccountID.map { "\($0):\(item.id)" }].compactMap { $0 })
        )
        // Legacy untyped refs remain usable for an explicit version choice, but
        // a positively mismatched kind can never contribute a playable version.
        let candidates = sources.filter {
            ($0.kind == nil || $0.kind == item.kind)
                && (activeAccountID == nil || $0.accountID == activeAccountID)
        }.flatMap { source -> [MediaVersion] in
            if source.versions.isEmpty,
               source.itemID == item.id, source.accountID == item.sourceAccountID {
                return item.versions.map {
                    $0.qualified(accountID: source.accountID, itemID: source.itemID, edition: item.edition)
                }
            }
            return source.selectableVersions
        }.filter {
            activeAccountID == nil || $0.sourceAccountID == activeAccountID
        }
        let version = versionID.flatMap { id -> MediaVersion? in
            if let exact = candidates.first(where: { $0.id == id }) { return exact }
            let legacy = candidates.filter {
                $0.playbackMediaSourceID == id
                    || ($0.playbackMediaSourceID == nil && $0.sourceItemID.map { "synth:\($0)" } == id)
            }
            // A raw id from an older snapshot must not choose an arbitrary owner.
            guard Set(legacy.map(\.id)).count == 1 else { return nil }
            return legacy.first
        }
        if let version,
           let backingID = version.sourceItemID,
           let backingAccountID = version.sourceAccountID {
            let isExplicit = explicit || item.editionOpeningSource == MediaItemSourceIdentity(
                accountID: backingAccountID, itemID: backingID
            )
            if var backingSource = sources.first(where: {
                $0.accountID == backingAccountID && $0.itemID == backingID
            }) {
                // A known mismatched owner must not be revived by the stale-ref fallback.
                guard backingSource.kind == nil || backingSource.kind == item.kind else { return item }
                if !backingSource.selectableVersions.contains(where: { $0.id == version.id }) {
                    backingSource.versions.append(version)
                }
                return item.selectingSource(backingSource, versionID: version.id, explicit: isExplicit)
            }
            let fallback = MediaSourceRef(
                accountID: backingAccountID,
                itemID: backingID,
                kind: item.kind,
                versions: [version],
                edition: version.edition
            )
            return item.selectingSource(fallback, versionID: version.id, explicit: isExplicit)
        }
        if let activeAccountID,
           let primary = compatible.first(where: {
               $0.accountID == activeAccountID && $0.itemID == item.id
           }) ?? compatible.first(where: { $0.accountID == activeAccountID })
                ?? sources.first(where: { $0.accountID == activeAccountID && $0.kind == nil }) {
            return item.selectingSource(
                primary, versionID: nil,
                explicit: explicit || item.editionOpeningSource == MediaItemSourceIdentity(
                    accountID: primary.accountID, itemID: primary.itemID
                )
            )
        }
        let copy = item.selectingVersion(
            versionID.flatMap { id in item.versions.first(where: { $0.id == id })?.playbackMediaSourceID }
        )
        if explicit || item.editionOpeningSource?.matches(item) == true,
           let account = copy.sourceAccountID {
            let own = MediaSourceRef(
                accountID: account, itemID: copy.id, libraryID: copy.libraryID,
                kind: copy.kind, versions: copy.versions, edition: copy.edition,
                resumePosition: copy.resumePosition, playedPercentage: copy.playedPercentage,
                unwatchedEpisodeCount: copy.unwatchedEpisodeCount,
                isPlayed: copy.isPlayed, hasBeenPlayed: copy.hasBeenPlayed,
                isFavorite: copy.isFavorite, lastPlayedAt: copy.lastPlayedAt
            )
            return copy.selectingSource(own, versionID: copy.selectedVersionID, explicit: true)
        }
        return copy
    }

    /// Returns a copy whose `resumePosition` is the cross-server furthest-progress
    /// resume for `sources` (see ``MediaItemMerger/playbackResumePosition(from:)``),
    /// so the routed play item resumes at the unified position regardless of which
    /// server backs it. Sources of another media kind cannot contribute watch
    /// state; a detail page may supply its show's sources while playing an episode.
    /// With no eligible sources, the item's own resume is preserved.
    func reconcilingPlaybackResume(acrossSources sources: [MediaSourceRef]) -> MediaItem {
        let compatible = sources.filter { $0.kind == nil || $0.kind == kind }
        guard !compatible.isEmpty else { return self }
        var copy = self
        copy.resumePosition = MediaItemMerger.playbackResumePosition(from: compatible)
        return copy
    }

    /// A human-friendly subtitle line, e.g. `S1 · E3` or the production year.
    public var subtitle: String? {  // l10n:content — "S"/"E" abbreviations are hand-built formatting, not copy; parentTitle/year are content
        if let season = seasonNumber, let episode = episodeNumber {
            return "S\(season) · E\(episode)"
        }
        if let parentTitle { return parentTitle }
        if let productionYear { return String(productionYear) }
        return nil
    }

    /// ``releaseDate`` rendered for display — abbreviated, locale-aware, and
    /// **fixed to UTC**.
    ///
    /// The time zone is not a detail: providers date a title by calendar day and
    /// we store that day at UTC midnight, so formatting it in the device's zone
    /// would show anyone west of Greenwich the day before. `nil` when the server
    /// never dated the item.
    public var releaseDateLabel: String? {  // l10n:content — date-format output, already locale-aware
        MediaItem.releaseDateLabel(for: releaseDate)
    }

    /// The shared formatting used by ``releaseDateLabel``, exposed so callers
    /// holding a loose date (rather than a whole item) format it identically.
    public static func releaseDateLabel(for date: Date?) -> String? {  // l10n:content — date-format output, already locale-aware
        guard let date else { return nil }
        return date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)
        )
    }

    /// Parses a bare `YYYY-MM-DD` calendar day into the instant of UTC midnight
    /// on that day, the storage contract for ``releaseDate``.
    ///
    /// Shared because more than one backend dates a title this way — Plex's
    /// `originallyAvailableAt` and TMDb's `release_date`/`first_air_date` through
    /// Seerr — and a per-caller parser is how the two would drift a day apart.
    /// Anchored to UTC: parsed in the device's zone the day would land on local
    /// midnight, and anyone east of Greenwich would read it back a date later. A
    /// format *style* rather than a `DateFormatter` so there is no mutable
    /// singleton to hand across concurrency domains. Anything longer than a bare
    /// day (an agent that wrote a full timestamp into the same field) is trimmed
    /// to its leading ten characters, which are the calendar day either way.
    public static func calendarDayReleaseDate(from raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.count >= 10
        else { return nil }
        return try? calendarDayStyle.parse(String(trimmed.prefix(10)))
    }

    private static let calendarDayStyle = Date.ISO8601FormatStyle(
        dateSeparator: .dash,
        timeZone: .gmt
    ).year().month().day()

    /// Snaps an absolute instant to the calendar day it was *meant* to be, for a
    /// backend that means a bare day but transmits a timestamp.
    ///
    /// Jellyfin is that backend. Its scrapers take TMDb/TheTVDB's bare `AirDate`,
    /// stamp it with the **server's** zone and convert to UTC
    /// (`DateTime.SpecifyKind(airDate, .Local).ToUniversalTime()`), then serialise
    /// with a hardcoded `Z`. A premiere of 14 April therefore leaves a UTC-5
    /// server as `2019-04-14T05:00:00Z` and a UTC+10 server as
    /// `2019-04-13T14:00:00Z` — and that second one is a different UTC *day*.
    /// Reading the day straight off the wire shows everyone using an eastern
    /// server the date a day early. It is a long-standing Jellyfin-side defect,
    /// not something a client can ask the server to stop doing.
    ///
    /// A shifted midnight is always exactly the server's own offset away from the
    /// true one, so the *nearest* midnight recovers the intended day from UTC−11:30
    /// through UTC+12 — every inhabited zone but two, and the tie-break is what
    /// buys the top of that range.
    ///
    /// The two it does not fix, and the one it costs:
    /// - **UTC+12:45 … +14** (Chatham Islands, New Zealand in summer, Kiritimati)
    ///   read a day early. They read a day early before this too — not a
    ///   regression, just out of reach.
    /// - **UTC−12** now reads a day *late*, where it used to be right. That is a
    ///   real (if tiny) regression, and it is the price of the tie: a −12 midnight
    ///   lands exactly 12 hours into the UTC day, the same distance as a +12 one,
    ///   and resolving ties to the later day is what makes +12 correct. New
    ///   Zealand, Fiji, Kamchatka and the Marshall Islands sit at +12; UTC−12 is
    ///   Baker and Howland Islands, which nobody lives on. Taking that trade
    ///   deliberately.
    ///
    /// Deliberately NOT for a value that is a genuine timestamp: rounding a real
    /// 20:00 broadcast would move it to the next day. Use it only on fields
    /// documented as a bare calendar day.
    public static func calendarDayReleaseDate(snapping instant: Date?) -> Date? {
        guard let instant else { return nil }
        let day: TimeInterval = 24 * 60 * 60
        let seconds = instant.timeIntervalSince1970
        // `.down` rather than truncation so instants before 1970 floor the same
        // direction as everything after it.
        let dayStart = (seconds / day).rounded(.down) * day
        return Date(
            // `>=`, not `>`, and load-bearing: a midnight from a UTC+12 server sits
            // exactly half a day in, so resolving the tie to the LATER day is what
            // makes New Zealand right (and UTC−12 wrong). Pinned by the `+12` case
            // in `MediaItemReleaseDateTests`.
            timeIntervalSince1970: (seconds - dayStart) >= day / 2 ? dayStart + day : dayStart
        )
    }

    /// The episode's place in the run — `S4 E1`.
    ///
    /// A tighter sibling of ``subtitle`` for places that already join with `·`,
    /// where the dotted form would produce "S4 · E1 · 22m" and read as three
    /// separate facts instead of one designation and a duration.
    /// `nil` unless both numbers are known.
    public var seasonEpisodeLabel: String? {  // l10n:content — "S"/"E" abbreviations are hand-built formatting, not copy
        guard let season = seasonNumber, let episode = episodeNumber else { return nil }
        return "S\(season) E\(episode)"
    }

    /// On-screen / voice talent, in billing order (crew filtered out).
    public var cast: [MediaPerson] {
        people.filter(\.isCast)
    }

    /// The first marketing tagline, when present.
    public var tagline: String? {
        taglines.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// A browsable library/collection root (Jellyfin "view").
public struct MediaLibrary: Codable, Hashable, Identifiable, Sendable {
    /// A library Plozz invented rather than read from a server.
    ///
    /// A file share has no library list, so the share provider derives buckets
    /// from what it found; Plex and Jellyfin fall back to a generic name when a
    /// section has none. In all of those cases the name is Plozz's own copy, and
    /// `title` — which is otherwise a server-supplied name — is the wrong place
    /// to translate. Views render the resource for this case and use `title`
    /// only when it is `nil`.
    ///
    /// Deliberately an enum and not a `LocalizedStringResource`: this type is
    /// `Codable` and `Hashable`, and a resource is neither hashable nor
    /// something to persist. The enum stores which library it is; the wording
    /// stays in the catalog and is resolved at render time.
    public enum SynthesizedName: String, Codable, Hashable, Sendable {
        case movies, tvShows, anime, browseFiles, collections, generic

        public var title: LocalizedStringResource {
            switch self {
            case .movies:  return "Movies"
            case .tvShows: return "TV Shows"
            case .anime:   return "Anime"
            case .browseFiles: return "Browse Files"
            case .collections: return "Collections"
            case .generic: return "Library"
            }
        }
    }

    public var id: String
    /// The server's name for this library. Content — EXCEPT when
    /// `synthesizedName` is set, in which case it is an English fallback for a
    /// name Plozz made up, and the resource should be preferred.
    public var title: String  // l10n:content — library name from the server; see synthesizedName
    /// Set when `title` is Plozz's wording rather than the server's.
    public var synthesizedName: SynthesizedName?
    /// Server library name qualifying a derived collection-list library.
    public var collectionSourceTitle: String?

    /// A Plozz-created server-wide directory, not a source of playable library media.
    public var isServerCollectionDirectory: Bool {
        kind == .collection && synthesizedName == .collections && collectionSourceTitle == nil
    }

    public var supportsUpcomingReleases: Bool {
        !isMusic && [.movie, .series, .mixedLibrary, .folder, .unknown].contains(kind)
    }

    public var localizedTitle: LocalizedStringResource? {
        if synthesizedName == .collections, let collectionSourceTitle {
            return "Collections in \(collectionSourceTitle)"
        }
        return synthesizedName?.title
    }
    public var kind: MediaItemKind
    public var imageURL: URL?

    /// Whether this collection directory has entries; nil means not established.
    public var hasCollections: Bool?

    /// Whether this library holds **music** (Plex "artist" sections, Jellyfin
    /// "music" collections). Music has its own dedicated tab, so a music library
    /// never appears on Home — the Home aggregator excludes it — but it is still a
    /// real library the user can enable/disable (disabling also removes it from the
    /// Music tab). Defaults to `false`; each provider sets it when mapping.
    public var isMusic: Bool

    /// The `Account.id` this library was fetched from, stamped by the aggregator
    /// so a tapped library can be browsed against its owning provider. `nil` when
    /// returned directly by a single provider.
    public var sourceAccountID: String?

    /// Other `Account.id`s that expose the *same* library (e.g. a "Movies"
    /// library that exists on both a Plex and a Jellyfin server), populated when
    /// the Home aggregator merges same-identity libraries across servers so a
    /// single tile browses every server's copy. Empty for a single-server
    /// library. The primary stays in `sourceAccountID`.
    public var additionalSourceAccountIDs: [String]

    /// Maps each contributing `Account.id` to **that server's** own container id
    /// for this merged library, so an aggregated browse can page every server's
    /// copy. Always contains the primary (`sourceAccountID` → `id`) once tagged.
    public var sourceContainerIDByAccount: [String: String]

    public init(
        id: String,
        title: String,  // l10n:content — library name from the server; see synthesizedName
        kind: MediaItemKind,
        synthesizedName: SynthesizedName? = nil,
        collectionSourceTitle: String? = nil,
        imageURL: URL? = nil,
        hasCollections: Bool? = nil,
        isMusic: Bool = false,
        sourceAccountID: String? = nil,
        additionalSourceAccountIDs: [String] = [],
        sourceContainerIDByAccount: [String: String] = [:]
    ) {
        self.id = id
        self.title = title
        self.synthesizedName = synthesizedName
        self.collectionSourceTitle = collectionSourceTitle
        self.kind = kind
        self.imageURL = imageURL
        self.hasCollections = hasCollections
        self.isMusic = isMusic
        self.sourceAccountID = sourceAccountID
        self.additionalSourceAccountIDs = additionalSourceAccountIDs
        self.sourceContainerIDByAccount = sourceContainerIDByAccount
        // Always keep the primary server addressable in the per-account map.
        if let sourceAccountID, self.sourceContainerIDByAccount[sourceAccountID] == nil {
            self.sourceContainerIDByAccount[sourceAccountID] = id
        }
    }

    /// Every account this library can be browsed from, primary first then the
    /// merged alternates in first-seen order. A single entry means there's only
    /// one server, so the aggregated-browse path collapses to a normal browse.
    public var allSourceAccountIDs: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for accountID in (sourceAccountID.map { [$0] } ?? []) + additionalSourceAccountIDs
        where seen.insert(accountID).inserted {
            result.append(accountID)
        }
        return result
    }

    /// This library's own container id on `accountID`, or `nil` when that server
    /// doesn't hold the library. Falls back to `id` for the primary account.
    public func containerID(forSourceAccountID accountID: String) -> String? {
        if let mapped = sourceContainerIDByAccount[accountID] { return mapped }
        if sourceAccountID == accountID { return id }
        return nil
    }

    /// Returns a copy of this library tagged as belonging to `accountID`, also
    /// recording this server's container id in the per-account map so a later
    /// cross-server merge can address it.
    public func taggingSource(_ accountID: String) -> MediaLibrary {
        var copy = self
        copy.sourceAccountID = accountID
        copy.sourceContainerIDByAccount[accountID] = id
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, kind, imageURL, isMusic, sourceAccountID
        case additionalSourceAccountIDs, sourceContainerIDByAccount
        case synthesizedName, collectionSourceTitle, hasCollections
    }

    /// Custom decoding so the cross-server fields (added after libraries were
    /// first persisted) default to empty when absent. Encoding stays synthesized.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        // Absent in anything persisted before synthesized names existed.
        synthesizedName = try container.decodeIfPresent(SynthesizedName.self, forKey: .synthesizedName)
        collectionSourceTitle = try container.decodeIfPresent(String.self, forKey: .collectionSourceTitle)
        kind = try container.decode(MediaItemKind.self, forKey: .kind)
        imageURL = try container.decodeIfPresent(URL.self, forKey: .imageURL)
        hasCollections = try container.decodeIfPresent(Bool.self, forKey: .hasCollections)
        isMusic = try container.decodeIfPresent(Bool.self, forKey: .isMusic) ?? false
        sourceAccountID = try container.decodeIfPresent(String.self, forKey: .sourceAccountID)
        additionalSourceAccountIDs = try container.decodeIfPresent([String].self, forKey: .additionalSourceAccountIDs) ?? []
        sourceContainerIDByAccount = try container.decodeIfPresent([String: String].self, forKey: .sourceContainerIDByAccount) ?? [:]
        if let sourceAccountID, sourceContainerIDByAccount[sourceAccountID] == nil {
            sourceContainerIDByAccount[sourceAccountID] = id
        }
    }
}

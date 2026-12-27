import Foundation
import Observation
import CoreModels
import CoreNetworking
import MetadataKit
import RatingsService

public typealias SeasonOverviewLoader = @Sendable (MediaItem, Int, Set<Int>, String) async -> [Int: SourcedValue<String>]

public struct SeasonOverviewRequest: Equatable, Sendable {
    fileprivate let seasonID, seriesID, language: String
    fileprivate let number: Int
    fileprivate let providerIDs: [String: String]
    fileprivate let revision: UUID
}

/// How much a season's cached episode list can be trusted.
///
/// A failed fetch and a genuinely empty season both cache `[]` — deliberately, so
/// neither re-requests on every focus change — but only one of them is an answer.
/// Rendering can treat them alike; anything *deciding* from the emptiness cannot,
/// or a single dropped request reads as "this season has no episodes" for as long
/// as the page stays open.
public enum SeasonLoadState: Equatable, Sendable {
    /// Never requested.
    case notLoaded
    /// The server answered. An empty array here means the season really is empty.
    case loaded([MediaItem])
    /// The request failed. The cached list is a placeholder, not an answer.
    case failed

    /// The episodes when they are authoritative, else `nil`.
    public var authoritativeEpisodes: [MediaItem]? {
        if case let .loaded(episodes) = self { return episodes }
        return nil
    }
}

/// One season's episode list, observed on its own.
///
/// ``ItemDetailViewModel`` keeps one per season, `@ObservationIgnored`, so a
/// view that reads the selected season through ``ItemDetailViewModel/episodes(for:)``
/// or ``ItemDetailViewModel/seasonLoadState(for:)`` is not re-evaluated when a
/// neighbouring season is prewarmed. Writes skip unchanged values for the same
/// reason.
@MainActor
@Observable
public final class SeasonEpisodesState {
    public let seasonID: String
    /// The cached list: live, restored from the snapshot, or `[]` after a failure.
    public private(set) var episodes: [MediaItem]?
    /// The last fetch failed, so `episodes` is a placeholder, not an answer.
    public private(set) var loadFailed = false
    /// `episodes` came from the on-disk snapshot and still awaits a live fetch.
    public private(set) var isFromSnapshot = false

    public init(seasonID: String) {
        self.seasonID = seasonID
    }

    public var loadState: SeasonLoadState {
        if loadFailed { return .failed }
        return episodes.map(SeasonLoadState.loaded) ?? .notLoaded
    }

    /// Episodes from a live fetch only: never a bounded snapshot, never a
    /// failure placeholder.
    public var liveEpisodes: [MediaItem]? {
        isFromSnapshot ? nil : loadState.authoritativeEpisodes
    }

    func setEpisodes(_ episodes: [MediaItem]?) {
        if self.episodes != episodes { self.episodes = episodes }
    }

    func setLoadFailed(_ failed: Bool) {
        if loadFailed != failed { loadFailed = failed }
    }

    func setFromSnapshot(_ fromSnapshot: Bool) {
        if isFromSnapshot != fromSnapshot { isFromSnapshot = fromSnapshot }
    }
}

@MainActor
@Observable
private final class SeriesResumeResolution {
    var isResolving = false
}

/// Loads full detail for an item plus its children (episodes/seasons), and
/// asynchronously enriches it with external ratings (IMDb/RT/Metacritic).
@MainActor
@Observable
public final class ItemDetailViewModel {
    public struct Detail: Equatable, Sendable {
        public var item: MediaItem
        public var children: [MediaItem]
        /// True once the children fetch has completed (so an empty `children` can
        /// be distinguished from "still loading"). Leaf items — which never have
        /// children — are considered loaded immediately.
        public var childrenLoaded: Bool = false
        public var childrenLoadFailed: Bool = false
        /// Collection membership failures are not authoritative empty results.
        public var collectionMembersState: LoadState<Int>?
        /// The series' cached upcoming-episode schedule, when one is known.
        ///
        /// Carried here rather than as its own observable property so it costs
        /// nothing against this type's tracked-property budget: `state` already
        /// invalidates readers, and the schedule only ever changes alongside a
        /// re-publish of it.
        public var upcomingSchedule: SeriesScheduleRecord?
        /// Regional release/watch facts for a synthetic external title. `nil` on
        /// ordinary library details and when no provider could answer.
        public var externalAvailability: ExternalTitleAvailability?
        /// Published with the detail so cached seasons and a later live resume
        /// answer cannot become independent, inconsistently observed states.
        public var serverResumeEpisode: MediaItem?
    }

    public private(set) var state: LoadState<Detail> = .idle {
        didSet {
            guard FanoutDiagnostics.isEnabled, case let .loaded(detail) = state else { return }
            FanoutDiagnostics.emit(
                "DETAILSTATE t=\(Int(ProcessInfo.processInfo.systemUptime * 1000)) "
                    + "id=\(detail.item.id) kind=\(detail.item.kind.rawValue) "
                    + "active=\(activeItemID) source=\(activeSourceAccountID ?? "-") "
                    + "children=\(detail.children.count) sources=\(sources.count) "
                    + "discovery=\(isDiscoveryItem)"
            )
        }
    }
    /// Publishes a settled detail only when it actually differs. Several load
    /// paths assigned `.loaded` twice in the same millisecond (measured on device),
    /// which re-rendered the whole hero for an identical value.
    private func publish(_ detail: Detail) {
        var detail = detail
        if let history = activeProvider?.trackerWatchHistory, history.enabled {
            detail.item = history.project(detail.item)
            detail.serverResumeEpisode = detail.serverResumeEpisode.map(history.project)
        }
        guard state.value != detail else { return }
        state = .loaded(detail)
        reconcileSeriesSelection()
    }

    /// True while a cached detail page is being read back from disk. The read is
    /// off-actor, so it always lands a turn or two after the first frame; surfaces
    /// that gate on "no content yet" use this to hold instead of flashing a
    /// skeleton (measured on device: the episode rail painted skeleton → cards on
    /// every detail open).
    ///
    /// Not observed on purpose: it is read during rendering, and every transition
    /// that matters already publishes `state`. Tracking it would add a property to an
    /// `@Observable` type whose budget is a decreasing-only ratchet (arch-guard).
    @ObservationIgnored public private(set) var isRestoringSnapshot = false
    @ObservationIgnored private var collectionLoadGeneration: UInt64 = 0

    // Keep Seerr links scoped to this detail, independent of cached metadata misses.
    private var discoveryTrailer: MediaItem?

    // A seeded hero can render before the provider lookup starts.
    private var resolvedTrailers: LoadState<[MediaItem]> = .loading
    public var isTrailerLookupPending: Bool {
        guard resolvedTrailers.isLoading, state.value?.item.kind != .collection else { return false }
        return isDiscoveryItem ? trailerPolicy.allowsYouTube : trailerPolicy.allowsServerTrailers
    }

    /// Playable trailers tagged with their owning account for playback.
    public private(set) var trailers: [MediaItem] {
        get {
            let items = resolvedTrailers.value ?? []
            if items.isEmpty, isDiscoveryItem, trailerPolicy.allowsYouTube, let discoveryTrailer {
                return [discoveryTrailer]
            }
            return items.filter { trailerPolicy.allows($0) }
        }
        set { resolvedTrailers = newValue.isEmpty ? .empty : .loaded(newValue) }
    }

    @ObservationIgnored private let trailerSettings: HeroBackgroundSettingsModel?
    @ObservationIgnored private var preparedTrailerPolicy: TrailerSourcePolicy?
    @ObservationIgnored private var trailerLoadGeneration: UInt64 = 0
    @ObservationIgnored private var trailerLoadNeedsRetry = false
    private var trailerPolicy: TrailerSourcePolicy {
        trailerSettings?.settings.trailerSources ?? HeroBackgroundSettings.default.trailerSources
    }

    public func canPlayTrailer(_ trailer: MediaItem) -> Bool {
        trailerPolicy.allows(trailer)
    }

    public func refreshTrailerPolicy() async {
        guard let preparedTrailerPolicy,
              preparedTrailerPolicy != trailerPolicy || trailerLoadNeedsRetry,
              let item = state.value?.item else { return }
        if isDiscoveryItem {
            await loadDiscoveryTrailer(for: item, sourceGeneration: sourceGeneration)
        } else if let activeProvider {
            await loadTrailers(for: item, provider: activeProvider, sourceGeneration: sourceGeneration)
        }
    }

    private func beginTrailerLoad() -> UInt64 {
        trailerLoadGeneration &+= 1
        preparedTrailerPolicy = trailerPolicy
        trailerLoadNeedsRetry = false
        resolvedTrailers = .loading
        return trailerLoadGeneration
    }

    private func isCurrentTrailerLoad(
        _ generation: UInt64, policy: TrailerSourcePolicy,
        item: MediaItem, sourceGeneration: UInt64
    ) -> Bool {
        !Task.isCancelled && trailerLoadGeneration == generation && trailerPolicy == policy
            && isStillLoaded(item, sourceGeneration: sourceGeneration)
    }

    private func finishTrailerLoad(_ generation: UInt64, sourceGeneration: UInt64) {
        guard trailerLoadGeneration == generation, self.sourceGeneration == sourceGeneration else { return }
        if Task.isCancelled {
            trailerLoadNeedsRetry = true
            if resolvedTrailers.isLoading { resolvedTrailers = .idle }
        } else if preparedTrailerPolicy == trailerPolicy, resolvedTrailers.isLoading {
            resolvedTrailers = .empty
        }
    }

    /// Local, playable extras for the active source. Loaded independently from
    /// the detail so missing or unavailable bonus material never blocks the page.
    private var resolvedExtrasState: LoadState<[MediaExtra]> = .idle
    public private(set) var extrasState: LoadState<[MediaExtra]> {
        get {
            guard case .loaded(let extras) = resolvedExtrasState else { return resolvedExtrasState }
            let allowed = extras.filter { !$0.item.isTrailer || trailerPolicy.allows($0.item) }
            return allowed.isEmpty ? .empty : .loaded(allowed)
        }
        set { resolvedExtrasState = newValue }
    }

    /// Per-season episode state. Not observed itself: each ``SeasonEpisodesState``
    /// is, so reading one season never observes another.
    @ObservationIgnored private var seasonStates: [String: SeasonEpisodesState] = [:]

    /// The stable state object for `seasonID`, created on first use so a view
    /// that reads a season before it loads observes the object its load fills.
    public func seasonState(for seasonID: String) -> SeasonEpisodesState {
        if let existing = seasonStates[seasonID] { return existing }
        let created = SeasonEpisodesState(seasonID: seasonID)
        seasonStates[seasonID] = created
        return created
    }

    /// Episodes for each season of a series, loaded lazily the first time a
    /// season is shown/focused and cached so re-focusing a tab is instant. Keyed
    /// by season id. Reading this observes every season; views read one season
    /// through ``episodes(for:)`` or ``seasonLoadState(for:)`` instead.
    public var seasonEpisodes: [String: [MediaItem]] {
        seasonStates.compactMapValues(\.episodes)
    }

    private func clearSeasonEpisodes() {
        for state in seasonStates.values {
            state.setEpisodes(nil)
            state.setLoadFailed(false)
            state.setFromSnapshot(false)
        }
    }
    @Observable @MainActor fileprivate final class EpisodeListEvidence {
        var seasons: [String: EpisodeRailDiagnostic.List] = [:]
        struct SeasonOverviews {
            let revision: UUID
            var filledEpisodeIDs: Set<String> = []
        }
        var overviews: [String: SeasonOverviews] = [:]
        var children: EpisodeRailDiagnostic.List = .unknown
    }
    private let listEvidence = EpisodeListEvidence()
    /// Keep edits to this series' episodes authoritative over late season and resume reads.
    @ObservationIgnored private var seasonWatchMutations: [MediaItemMutation] = []
    /// Local edits remain authoritative while this page is open and writes are
    /// still converging. Metadata/snapshot responses must not undo them.
    @ObservationIgnored private var detailWatchMutations: [(mutation: MediaItemMutation, date: Date)] = []
    /// The episode this series should resume at, as the **server** reports it.
    ///
    /// Season containers cannot be trusted to answer this. Measured on a real
    /// library, every season of a part-watched show came back
    /// `played=false started=false pct=nil last=nil` — no watch state whatsoever —
    /// so anything inferred from them was working from blanks and fell through to
    /// "the first season in the list". Jellyfin and Plex both count only
    /// *completed* children, so a season someone is part-way through an episode of
    /// reports nothing at all.
    ///
    /// The Continue Watching feed asks the server directly and gets it right —
    /// it is the same data behind the Home rail. `nil` until known, or when the
    /// server has no resume point. Observed through `state`: cached seasons can
    /// render before this live answer without changing their ids when it arrives.
    public var serverResumeEpisode: MediaItem? { state.value?.serverResumeEpisode }
    private let resumeResolution = SeriesResumeResolution()
    public var isResolvingServerResume: Bool { resumeResolution.isResolving }
    /// Page-scoped series selection authority (opening season, browsed season,
    /// and resting Play target), independent of whether the lazy episode rail
    /// has mounted.
    @ObservationIgnored public let seriesSelection = DetailSeriesSelection()

    private final class SeasonLoad: @unchecked Sendable {
        enum WaitResult: Sendable {
            case completed
            case invalidated(generation: UInt64)
            case callerCancelled
            case superseded(SeasonLoad)
        }

        let token: UUID
        var task: Task<Void, Never>?
        private var result: WaitResult?
        private var waiters: [UUID: CheckedContinuation<WaitResult, Never>] = [:]

        init(token: UUID) {
            self.token = token
        }

        deinit {
            task?.cancel()
        }

        @MainActor
        func wait() async -> WaitResult {
            if let result { return result }
            if Task.isCancelled { return .callerCancelled }

            let waiterID = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if let result {
                        continuation.resume(returning: result)
                    } else if Task.isCancelled {
                        continuation.resume(returning: .callerCancelled)
                    } else {
                        waiters[waiterID] = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelWaiter(waiterID)
                }
            }
        }

        @MainActor
        func finish() {
            resolve(.completed)
        }

        @MainActor
        func invalidate(generation: UInt64) {
            resolve(.invalidated(generation: generation))
        }

        @MainActor
        func supersede(with replacement: SeasonLoad) {
            resolve(.superseded(replacement))
            task?.cancel()
        }

        @MainActor
        private func cancelWaiter(_ waiterID: UUID) {
            waiters.removeValue(forKey: waiterID)?.resume(returning: .callerCancelled)
        }

        @MainActor
        private func resolve(_ result: WaitResult) {
            guard self.result == nil else { return }
            self.result = result
            let pending = Array(waiters.values)
            waiters.removeAll()
            pending.forEach { $0.resume(returning: result) }
        }
    }
    /// One authoritative request per season. Every foreground/background caller
    /// awaits the same task so a prewarm can never make a user selection return
    /// before its episodes are available.
    private nonisolated(unsafe) var seasonLoads: [String: SeasonLoad] = [:]
    /// Every invalidation advances the generation. A reload permits callers from
    /// its generation to follow a replacement; suspend/source-switch invalidation
    /// records a stop generation so older waiters can never retry after an ABA.
    private var seasonLoadGeneration: UInt64 = 0
    private var lastNonRetrySeasonLoadGeneration: UInt64 = 0
    private var seasonLoadingSuspended = false
    private var seasonLoadingResumeSourceGeneration: UInt64?
    private let seasonEpisodeRosters = SeasonEpisodeRosterModel()
    /// Full per-item episode facts used by the hero. Deliberately separate from
    /// `seasonEpisodes`: enriching a focused hero must not replace the visible rail.
    private let episodeBadgeEnrichment = EpisodeBadgeEnrichmentModel()
    private let playbackInventoryState = DetailPlaybackInventoryState()
    public var playbackInventoryRetryError: LocalizedStringResource? {
        get { playbackInventoryState.retryError }
        set { playbackInventoryState.retryError = newValue }
    }

    public func hasNoPlaybackStreams(for item: MediaItem) -> Bool {
        (item.sourceAccountID == nil || item.sourceAccountID == activeSourceAccountID)
            && playbackInventoryState.noStreamItemIDs.contains(item.id)
    }

    public func isRetryingPlaybackInventory(for item: MediaItem) -> Bool {
        (item.sourceAccountID == nil || item.sourceAccountID == activeSourceAccountID)
            && playbackInventoryState.retryingItemIDs.contains(item.id)
    }

    public func retryPlaybackInventory(for item: MediaItem) async {
        guard hasNoPlaybackStreams(for: item),
              playbackInventoryState.retryingItemIDs.insert(item.id).inserted else { return }
        let generation = sourceGeneration
        playbackInventoryRetryError = nil
        defer {
            if sourceGeneration == generation { playbackInventoryState.retryingItemIDs.remove(item.id) }
        }
        do {
            _ = try await loadPlaybackVersions(for: item)
        } catch {
            guard sourceGeneration == generation, !Task.isCancelled,
                  !(error is CancellationError), (error as? AppError) != .cancelled else { return }
            playbackInventoryRetryError = PlaybackVersionChoiceModel.reportFailure(error, stage: "inventory-retry")
        }
    }
    /// When this detail is a series, context propagated onto its episodes so each
    /// episode resolves fallback artwork/routing with full series metadata.
    private var seriesEpisodeContext: SeriesEpisodeContext?

    /// When the requested item was a season, the id of that season. A season
    /// never renders its own page — `load()` transparently redirects to the
    /// parent series, and the series page uses this to pre-select the season the
    /// user actually tapped. `nil` for non-season loads.
    public private(set) var preselectedSeasonID: String?

    /// Stable identity for the active movie/series source. Includes the account so
    /// switching servers re-resolves even when two backends use the same item id.
    public var themeMusicPlaybackID: String? {
        guard !isDiscoveryItem, let activeProvider,
              case let .loaded(detail) = state,
              detail.item.kind == .movie || detail.item.kind == .series else {
            return nil
        }
        return "\(activeSourceAccountID ?? activeProvider.kind.rawValue):\(activeItemID)"
    }

    /// A source-specific library browse is an intentional source choice. Playback
    /// must remain on that server unless the viewer changes the source picker.
    public var isLibraryOriginPinned: Bool {
        originSourceAccountID != nil
    }

    /// Resolves theme audio as a best-effort decorative enhancement.
    public func resolveThemeMusic() async -> ThemeMusic? {
        guard themeMusicPlaybackID != nil, let activeProvider else { return nil }
        do {
            let theme = try await activeProvider.themeMusic(for: activeItemID)
            if let theme {
                PlozzLog.app.info(
                    "Theme music: resolved item=\(activeItemID) source=\(theme.playbackSource.redactedLabel)"
                )
            }
            return theme
        } catch {
            PlozzLog.app.error(
                "Theme music: resolve failed item=\(activeItemID) error=\(String(describing: error))"
            )
            return nil
        }
    }

    private let provider: (any MediaProvider)?
    private let itemID: String
    private let ratingsProvider: any ExternalRatingsProviding
    @ObservationIgnored private var detailMetadataResolver: @Sendable (MediaItem, String) async -> MetadataEnrichment
    /// External until a real library source is resolved. Both shells observe this
    /// instead of freezing the index's ownership answer at navigation time.
    public private(set) var isDiscoveryItem: Bool
    /// For a discovery item, fetches its current request/availability + download
    /// progress from Seerr (by TMDB id). Called on every `load()` so reopening a
    /// title requested in an earlier visit reflects the real "Requested"/
    /// "Downloading" state instead of the stale "Request" seeded from the search
    /// result. `nil` (or a `nil` result) leaves the seeded state untouched.
    private let discoveryStatusRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
    /// Loads a season's complete canonical metadata roster. Kept separate from
    /// ``seasonEpisodes`` because metadata-only rows are never playable library
    /// items and must not enter snapshots or download flows.
    private let seasonEpisodeRosterLoader:
        (@Sendable (MediaItem, Int) async -> SeasonEpisodeRosterResult)?
    private let seasonOverviewLoader: SeasonOverviewLoader?
    @ObservationIgnored private var externalMetadataResolver:
        @Sendable (MediaItem, String) async -> ExternalTitleMetadata
    private let availabilityRegionCode: String

    /// The currently *active* source the page is showing. Defaults to the base
    /// `provider`/`itemID`/`sourceAccountID` the page was opened with, but is
    /// re-pointed by ``switchToSource(accountID:)`` so a **series** can switch to
    /// another server's copy IN PLACE (reloading that server's seasons/episodes)
    /// without pushing a new navigation entry. All loads/fetches/tagging/snapshot
    /// keying go through these, never the immutable base, so an in-place switch
    /// re-keys cleanly. The base lets are kept so the page's original identity is
    /// recoverable and the documented immutability of the opened source holds.
    private var activeProvider: (any MediaProvider)? {
        didSet {
            if oldValue?.trackerWatchHistory !== activeProvider?.trackerWatchHistory { observeWatchHistory() }
        }
    }
    private var activeItemID: String
    private var activeSourceAccountID: String?
    private let editionOpeningSource: MediaItemSourceIdentity?
    private let openingEdition: String?
    /// Invalidates every publication owned by an older active source, including
    /// the initial load and its snapshot restore.
    private var sourceGeneration: UInt64 = 0
    @ObservationIgnored private var returnRefreshGeneration: UInt64 = 0
    /// Resolves a metadata-supplied YouTube link, used only
    /// when the provider surfaces no local or server trailer. Injectable so tests
    /// can avoid the network.
    private let onlineTrailerResolver: OnlineTrailerResolving
    /// Selects a valid external video id without probing YouTube playback.
    private let playableVideoIDResolver: PlayableTrailerResolving
    /// Memo of trailer-resolution outcomes so a revisited detail page surfaces its
    /// Trailer button instantly instead of repeating metadata requests. Injected
    /// so tests can supply an isolated cache.
    private let trailerCache: TrailerResolutionCache
    /// The account this item belongs to, propagated so the detail item and its
    /// children stay tagged with their owning provider as the user drills down
    /// (children come from the provider untagged). `nil` outside aggregated flows.
    private let sourceAccountID: String?

    /// The **origin** server this detail was opened from, when that origin should
    /// drive the default source.
    ///
    /// Set only when the detail was reached from a single specific server's
    /// **library tile** (browse): the cross-server picker uses *this* account as a
    /// **soft** tie-break — its copy wins only among otherwise-equal candidates,
    /// never over a more-local or higher-quality copy (the user can still switch).
    /// `nil` for titles opened from the cross-server-merged Home/Search rows, which
    /// keep the smart best default. See
    /// ``CrossSourceSelector/bestSelection(from:capabilities:preferring:)``.
    public let originSourceAccountID: String?

    /// The cross-server sources of this (possibly merged) title, threaded in from
    /// the merged card so the detail page can offer a **server picker** and play
    /// from any server. Empty for a single-server item. The primary source's
    /// versions/watch-state are seeded from the loaded detail; alternates are
    /// enriched off the critical path (see ``enrichAlternateSources``).
    private var initialSources: [MediaSourceRef]
    @ObservationIgnored private var rejectedSourceIDs: Set<String>
    /// Resolves an account id to its provider so alternate-server copies can be
    /// fetched for their versions/watch-state. Returns `nil` for unknown accounts
    /// (e.g. a server signed out since the merge).
    private let alternateProviderResolver: (String) -> (any MediaProvider)?

    /// Discovers *other servers* that host this same title and returns the unified
    /// cross-server source list (primary first), so a title surfaced from a single
    /// server (e.g. a Home row that only one server put in "Recently Added") still
    /// gets a server picker. Given the loaded primary item it searches the other
    /// accounts, merges by ``MediaItemIdentity``, and returns every matching
    /// server's ``MediaSourceRef``. Also resolves an external title's first library
    /// copy when the index has no entry. Ordinary library details use it only for
    /// off-critical-path picker enrichment.
    private let crossServerSourceResolver: (@Sendable (MediaItem) async -> CrossServerSourceResolution)?
    private let identitySources: (MediaItem) -> [MediaSourceRef]

    /// The enriched per-server sources for this title, primary first. Drives the
    /// detail server picker; each entry's `versions` fill in as alternate servers
    /// resolve. Empty for a single-server title (no picker shown).
    public private(set) var sources: [MediaSourceRef] = []

    /// Single-source pages have no picker entries, but playback still needs
    /// their opening source stamped with the current detail, not the old card.
    public var playbackSources: [MediaSourceRef] {
        guard var item = state.value?.item else { return initialSources }
        item.sources = sources.isEmpty ? initialSources.map { stampedPrimarySource($0, from: item) } : sources
        return activeProvider?.projectingWatchHistory(item).sources ?? item.sources
    }

    /// Accounts whose alternate-source enrichment fetch **failed** (server offline
    /// / unreachable), so the server picker can grey them out as "Offline" and
    /// block selecting a copy that can't load. Populated off the critical path as
    /// alternate sources are probed; the active source is never listed here (it
    /// loaded, so it's reachable).
    public private(set) var unreachableSourceAccountIDs: Set<String> = []

    /// The current server described as a ``MediaSourceRef`` **for display**, built
    /// from the active provider. Unlike ``sources`` (deliberately empty for a
    /// single-server title so no picker shows), this is populated for library
    /// details and nil for provider-free external details, so the
    /// detail "Playback" card can show the server + connection even for the common
    /// one-server case. Prefers the matching enriched source when the multi-server
    /// picker is populated so its richer metadata (e.g. resolved locality) wins.
    public var currentSourceForDisplay: MediaSourceRef? {
        guard let activeProvider else { return nil }
        if let match = sources.first(where: { $0.accountID == activeSourceAccountID && $0.itemID == activeItemID })
            ?? sources.first(where: { $0.accountID == activeSourceAccountID }) {
            return Self.fillingSourceDisplayMetadata(in: match, provider: activeProvider)
        }
        return MediaSourceRef(
            accountID: activeSourceAccountID ?? activeProvider.session.server.id,
            itemID: activeItemID,
            providerKind: activeProvider.kind,
            serverName: activeProvider.session.server.name,
            accountName: activeProvider.session.userName,
            locality: activeProvider.connectionLocality
        )
    }

    /// Numbered seasons owned across every currently-known server copy of this
    /// series. Seerr may be connected to only one library server; reconciling all
    /// Plozz sources prevents offering a season that is already playable elsewhere.
    public func ownedSeasonNumbersAcrossSources() async -> Set<Int> {
        var numbers = Set(state.value?.children.compactMap { child in
            (child.kind == .season || child.kind == .episode) && child.locallyValidatedPlayableSource
                ? child.seasonNumber : nil
        } ?? [])
        let sourceSnapshot = sources
        for source in sourceSnapshot {
            if source.accountID == activeSourceAccountID, source.itemID == activeItemID {
                continue
            }
            guard let provider = alternateProviderResolver(source.accountID),
                  let children = try? await provider.children(of: source.itemID)
            else { continue }
            numbers.formUnion(children.compactMap { child in
                (child.kind == .season || child.kind == .episode) && child.locallyValidatedPlayableSource
                    ? child.seasonNumber : nil
            })
        }
        return numbers
    }
    /// In-flight enrichment pass for alternate sources. Kept cancellable so a
    /// reload/navigation change can drop stale work promptly.
    // `nonisolated(unsafe)` so the nonisolated `deinit` can cancel these handles.
    // Every mutation happens on the main actor (cancel-and-replace inside isolated
    // methods); `deinit` only runs once the last reference is gone, so there is no
    // concurrent access. `Task` is Sendable, so cancelling is safe from anywhere.
    private nonisolated(unsafe) var alternateSourceEnrichmentTask: Task<Void, Never>?
    /// In-flight cross-server discovery pass (search other accounts for this
    /// title). Cancellable so a reload/navigation change drops stale work.
    private nonisolated(unsafe) var crossServerDiscoveryTask: Task<Void, Never>?
    /// Off-critical-path restore of the persisted snapshot. Raced against the live
    /// `provider.item(id:)` fetch so first paint is NEVER gated on a (possibly
    /// disk-contended) snapshot read — it only paints/enriches if it wins and
    /// never downgrades a fresher render. Cancelled on each new load.
    private nonisolated(unsafe) var snapshotRestoreTask: Task<Void, Never>?
    private nonisolated(unsafe) var serverRatingsTask: Task<Void, Never>?
    private nonisolated(unsafe) var relatedTitlesTask: Task<Void, Never>?
    @ObservationIgnored private var relatedTitlesItem: MediaItem?
    /// Set once the live fetch publishes fresh detail, so a late snapshot restore
    /// never clobbers a fresher hero.
    @ObservationIgnored private var hasPaintedFreshDetail = false
    /// Coalesces snapshot writes to AT MOST one in flight per view model: a burst
    /// of state changes (children arrive, episodes prewarm, cross-server discovery,
    /// alternate-source updates) used to each fire a full-snapshot encode+write,
    /// flooding the cache's I/O queue and starving the NEXT page's snapshot read
    /// for many seconds. Cancel-and-replace + a short debounce collapses the burst
    /// into a single write of the latest snapshot.
    private nonisolated(unsafe) var pendingSnapshotWrite: Task<Void, Never>?
    /// Bound concurrent alternate-server detail fetches to keep Home-opened
    /// details responsive and avoid saturating startup/network image traffic.
    private static let alternateSourceFanoutLimit = 3

    /// True when running inside an XCTest host. The speculative-work dwell gates
    /// below are wall-clock timers that exist purely to suppress work during
    /// rapid on-device navigation churn; under tests they would only add (and
    /// race) multi-second delays, so they collapse to zero and the enrichment
    /// runs deterministically — exactly the behavior these suites assert.
    private static let isRunningUnderTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Dwell before any speculative discovery fan-out (cross-server discovery,
    /// alternate-source fetch) fires. A page tapped through in under this window
    /// pays zero speculative cost. Zero under tests. Trailer metadata has its
    /// own dwell on the awaited path.
    private static var enrichmentDwellNanos: UInt64 { isRunningUnderTests ? 0 : 800_000_000 }
    /// Settle time before a bounded one-frame stream probe. This task is separate
    /// from cross-server discovery so an explicit source switch restarts it for
    /// the newly selected provider without rerunning unrelated fan-out.
    private static var streamProbeDwellNanos: UInt64 {
        isRunningUnderTests ? 0 : 2_300_000_000
    }

    /// Avoid speculative trailer metadata requests while navigating quickly.
    private static var trailerMetadataDwellNanos: UInt64 { isRunningUnderTests ? 0 : 1_700_000_000 }

    /// In-flight SPECULATIVE discovery (cross-server picker + alternate-source
    /// watch-state), owned as a cancellable task that `load()` does NOT await.
    /// Decoupling it from `load()` means a navigate-away (which cancels via
    /// ``suspendEnrichment()``) stops the multi-server search fan-out from running
    /// to completion on the next page's back — the cooperative-pool starvation
    /// that left a freshly-opened detail's `provider.item` unscheduled for 15–20s
    /// after tapping through several titles. Trailers + ratings, by contrast, are
    /// awaited on the `load()` path (see ``runTrailersAndRatings(for:)``).
    private nonisolated(unsafe) var enrichmentTask: Task<Void, Never>?
    @ObservationIgnored private var detailMetadataTask: Task<Void, Never>?
    @ObservationIgnored private var episodePrefetchTask: Task<Void, Never>?
    private struct CompletedLoadSource: Equatable {
        let generation: UInt64
        let itemID: String
        let accountID: String?
    }
    /// Set only when `load()` ran to its end uncancelled for this source.
    @ObservationIgnored private var completedLoadSource: CompletedLoadSource?
    /// `load()` awaits cast and metadata, but hiding the page cancels that fetch
    /// without necessarily cancelling the load, so such a load is not finished.
    @ObservationIgnored private var enrichmentSuspendedDuringLoad = false
    /// Watch mutations can move the server's resume episode, which they cannot
    /// recompute locally. A reveal with changes newer than the last server load or
    /// return refresh fetches them; a failed or superseded refresh leaves them pending.
    @ObservationIgnored private var watchChangeCount: UInt64 = 0
    @ObservationIgnored private var refreshedWatchChangeCount: UInt64 = 0
    /// Hiding the page cancels the opening-season prefetch; a kept page restarts it.
    @ObservationIgnored private var openingSeasonPrefetchID: String?
    /// Season whose episodes the viewer most recently had on screen; the snapshot
    /// persists that one so a revisit paints the rail immediately.
    @ObservationIgnored private var lastLoadedSeasonID: String?
    /// The season a series page shows (see ``setActiveSeason(_:)``). Extras wait
    /// for it, not for a neighbouring prewarm.
    @ObservationIgnored private var activeSeasonID: String?
    /// True while a series' extras fan-out (`1 + seasons.count` requests) waits
    /// for the active season's episodes to settle, so it doesn't compete with
    /// them. `extrasState` stays `.idle` meanwhile: no spinner before episodes.
    @ObservationIgnored public private(set) var extrasDeferred = false
    private struct DeferredExtrasContext {
        let item: MediaItem
        let children: [MediaItem]
        let provider: any MediaProvider
        let sourceGeneration: UInt64
    }
    @ObservationIgnored private var pendingExtrasContext: DeferredExtrasContext?
    private nonisolated(unsafe) var deferredExtrasTask: Task<Void, Never>?
    /// A `.season` opened with its parent series already known: `load()` fetches
    /// that series directly instead of first fetching the season to learn it.
    @ObservationIgnored private let initialSeasonRedirect: (seasonID: String, seriesID: String)?
    private let prefetchesOpeningSeason: Bool
    private nonisolated(unsafe) var streamProbeTask: Task<Void, Never>?
    @ObservationIgnored private var completedStreamProbeKey: String?
    /// The fully-loaded item enrichment is keyed to, so a page returned to (popped
    /// back onto) can resume the speculative discovery that was suspended on
    /// disappear.
    private var enrichmentItem: MediaItem?
    /// Set once speculative discovery (alternate sources + cross-server) has been
    /// kicked off, so resuming on reappear doesn't restart already-running work.
    @ObservationIgnored private var enrichmentComplete = false
    /// This page's ``EnrichmentScheduler`` generation token. Stamped when the page
    /// becomes the active detail; the scheduler drops any background work tagged
    /// with an older token before it hits the network, so tapping quickly through
    /// titles collapses to just the page landed on instead of piling a dozen
    /// cross-server search fan-outs onto the cooperative pool.
    private var enrichmentGeneration: UInt64 = 0

    /// Persistent stale-while-revalidate store of this title's resolved detail
    /// (item + children + episodes + cross-server sources). On a revisit `load()`
    /// paints the last-known snapshot instantly, then refreshes it from the
    /// network — so a show you've opened before never shows a cold spinner.
    /// Resolves titles related to this one. `nil` in contexts that don't show the
    /// row (previews, tests), which makes the whole feature inert rather than
    /// conditional at every call site.
    public let relatedTitlesLoader: RelatedTitlesLoader?
    private let snapshotCache: DetailSnapshotCache
    @ObservationIgnored public private(set) var metadataLanguage: String
    @ObservationIgnored private var openingResolver: (@MainActor () async throws -> DetailOpeningResolution)?
    @ObservationIgnored private var isResolvingOpening = false
    private let discoverySeed: MediaItem?
    private let usesDefaultExternalMetadataResolver: Bool
    @ObservationIgnored private var nativeDetailItem: MediaItem?
    /// List seeds and restored snapshots do not establish the preferred artwork
    /// source. Release only this visual gate when native/discovery identity settles.
    private let presentationReadiness = DetailPresentationReadiness()
    public private(set) var artworkSourceIsReady: Bool {
        get { presentationReadiness.artworkSourceIsReady }
        set { presentationReadiness.artworkSourceIsReady = newValue }
    }
    /// A valid cached page is usable before the live artwork source is resolved.
    public var metadataIsReady: Bool { presentationReadiness.metadataIsReady }
    @ObservationIgnored private var interruptedLanguageSeasonIDs: Set<String> = []
    /// Stable per-title key for ``snapshotCache``. Scoped by owning account so the
    /// same id on two servers or in two languages caches independently. Routes to a series share a
    /// key (they're all built with the series id as `itemID`).
    /// How many of a restored season's episodes are hydrated into memory on a
    /// revisit. Bounded so a long-running show cannot make page-open cost scale with
    /// its whole episode list on the smallest supported device.
    static let maxRestoredEpisodesPerSeason = 80

    /// The id this page was opened with, before `adoptLibraryItemIDForActiveAccountIfNeeded`
    /// re-points `activeItemID` at the library copy. A snapshot written after that
    /// adoption is stored under the library id, so a page reopened with the original id
    /// (a discovery/watchlist entry — commonly an anime title) would miss its cache and
    /// paint placeholders every time.
    private let navigationItemID: String

    private var snapshotKey: String {
        snapshotKey(for: activeItemID)
    }

    private func snapshotKey(for itemID: String) -> String {
        let key = Self.snapshotKey(itemID: itemID, accountID: activeSourceAccountID, language: metadataLanguage)
        return activeProvider?.trackerWatchHistory?.enabled == true ? key + "|tracker-watch" : key
    }

    public nonisolated static func snapshotKey(itemID: String, accountID: String?, language: String) -> String {
        let key = "\(accountID ?? "_")|\(itemID)"
        let language = Locale.canonicalLanguageIdentifier(from: language)
        return language == "en" ? key : "\(key)|text-language-v2:\(language)"
    }

    public init(
        provider: (any MediaProvider)?,
        itemID: String,
        initialItem: MediaItem? = nil,
        initialResumeEpisode: MediaItem? = nil,
        isDiscoveryItem: Bool = false,
        discoveryStatusRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? = nil,
        loadSeasonEpisodeRoster:
            (@Sendable (MediaItem, Int) async -> SeasonEpisodeRosterResult)? = nil,
        externalMetadataResolver: (@Sendable (MediaItem, String) async -> ExternalTitleMetadata)? = nil,
        availabilityRegionCode: String =
            Locale.current.region?.identifier ?? "US",
        ratingsProvider: any ExternalRatingsProviding = DisabledRatingsProvider(),
        detailMetadataResolver: @escaping @Sendable (MediaItem) async -> MetadataEnrichment = { _ in MetadataEnrichment() },
        metadataLanguage: String = "en",
        sourceAccountID: String? = nil,
        originSourceAccountID: String? = nil,
        onlineTrailerResolver: @escaping OnlineTrailerResolving = ItemDetailViewModel.defaultOnlineTrailerResolver,
        playableVideoIDResolver: @escaping PlayableTrailerResolving = ItemDetailViewModel.defaultPlayableVideoIDResolver,
        trailerCache: TrailerResolutionCache = .shared,
        trailerSettings: HeroBackgroundSettingsModel? = nil,
        initialSources: [MediaSourceRef] = [],
        alternateProviderResolver: @escaping (String) -> (any MediaProvider)? = { _ in nil },
        crossServerSourceResolver: (@Sendable (MediaItem) async -> CrossServerSourceResolution)? = nil,
        identitySources: @escaping (MediaItem) -> [MediaSourceRef] = { _ in [] },
        relatedTitlesLoader: RelatedTitlesLoader? = nil,
        snapshotCache: DetailSnapshotCache = .ephemeral,
        openingResolver: (@MainActor () async throws -> DetailOpeningResolution)? = nil,
        localizedDetailMetadataResolver: (@Sendable (MediaItem, String) async -> MetadataEnrichment)? = nil,
        seasonOverviewLoader: SeasonOverviewLoader? = nil,
        /// Opt-in: prefetch the season the page opens on. Off by default — the
        /// rail loads when it is actually shown, matching upstream lazy loading;
        /// eager prefetch competed with the page's first paint during the push.
        prefetchesOpeningSeason: Bool = false
    ) {
        self.relatedTitlesLoader = relatedTitlesLoader
        self.editionOpeningSource = initialItem?.editionOpeningSource
        self.openingEdition = initialItem?.edition
        self.provider = provider
        self.itemID = itemID
        self.navigationItemID = itemID
        self.activeProvider = provider
        self.activeItemID = itemID
        self.isDiscoveryItem = isDiscoveryItem
        self.discoveryStatusRefresh = discoveryStatusRefresh
        self.seasonEpisodeRosterLoader = loadSeasonEpisodeRoster
        self.seasonOverviewLoader = seasonOverviewLoader
        self.externalMetadataResolver = externalMetadataResolver ?? {
            await ExternalTitleMetadataResolver.shared.resolve(
                item: $0, regionCode: $1, language: metadataLanguage
            )
        }
        self.availabilityRegionCode = availabilityRegionCode
        // Fall back to the library-origin account when a direct source tag is
        // absent, so a played item is always attributed to the account it was
        // browsed from (a local media share persists resume/played state keyed by
        // this id — dropping it silently routes the write to the primary server
        // instead, which is why a share's resume never survived a relaunch).
        self.activeSourceAccountID = sourceAccountID ?? originSourceAccountID
        self.ratingsProvider = ratingsProvider
        self.detailMetadataResolver = localizedDetailMetadataResolver ?? { item, _ in
            await detailMetadataResolver(item)
        }
        self.metadataLanguage = Locale.canonicalLanguageIdentifier(from: metadataLanguage)
        self.sourceAccountID = sourceAccountID
        self.originSourceAccountID = originSourceAccountID
        self.onlineTrailerResolver = onlineTrailerResolver
        self.playableVideoIDResolver = playableVideoIDResolver
        self.trailerCache = trailerCache
        self.trailerSettings = trailerSettings
        self.initialSources = initialSources
        self.rejectedSourceIDs = initialItem?.rejectedSourceIDs ?? []
        self.alternateProviderResolver = alternateProviderResolver
        self.crossServerSourceResolver = crossServerSourceResolver
        self.identitySources = identitySources
        self.snapshotCache = snapshotCache
        if let initialItem, initialItem.kind == .season, initialItem.id == itemID,
           initialItem.sourceAccountID == nil || initialItem.sourceAccountID == (sourceAccountID ?? originSourceAccountID),
           let seriesID = initialItem.seriesID, !seriesID.isEmpty {
            self.initialSeasonRedirect = (seasonID: itemID, seriesID: seriesID)
        } else {
            self.initialSeasonRedirect = nil
        }
        self.openingResolver = openingResolver
        self.prefetchesOpeningSeason = prefetchesOpeningSeason
        self.discoverySeed = isDiscoveryItem ? initialItem : nil
        self.usesDefaultExternalMetadataResolver = externalMetadataResolver == nil

        // Seed the hero from the list item the user just tapped so the detail
        // screen's first paint is INSTANT — before `provider.item(id:)` returns.
        // `load()` then swaps in the fully-detailed item (and children/ratings)
        // in place without ever dropping back to a loading/skeleton state.
        if let initialItem {
            var seeded = self.activeSourceAccountID.map(initialItem.taggingSource) ?? initialItem
            if seeded.kind == .season, let seriesID = seeded.seriesID {
                preselectedSeasonID = seeded.id
                seeded = SeriesEpisodeEntry.seriesSeed(
                    from: seeded, seriesID: seriesID, sourceAccountID: seeded.sourceAccountID
                )
            } else if seeded.kind == .episode, seeded.seriesID == itemID, seeded.id != itemID {
                seeded = SeriesEpisodeEntry.seriesSeed(
                    from: seeded, seriesID: itemID, sourceAccountID: seeded.sourceAccountID
                )
            }
            let resume = initialResumeEpisode.flatMap { episode -> MediaItem? in
                guard provider?.trackerWatchHistory?.enabled != true else { return nil }
                guard episode.kind == .episode,
                      episode.locallyValidatedPlayableSource,
                      episode.seriesID == itemID,
                      episode.sourceAccountID == self.activeSourceAccountID else { return nil }
                return episode
            }
            self.publish(Detail(item: seeded, children: [], serverResumeEpisode: resume))
            // Begin the related-title metadata lookup while the view is being
            // built, not after `load()` publishes full detail. The resolver chain
            // (AniList/TMDb/Trakt) is the slowest part of the Related row and is
            // independent of the primary item fetch.
            relatedTitlesLoader?.prepareRecommendations(for: seeded)
        }
        observeWatchHistory()
    }

    private func observeWatchHistory() {
        guard let history = activeProvider?.trackerWatchHistory else { return }
        withObservationTracking {
            _ = history.revision
        } onChange: { [weak self, weak history] in
            Task { @MainActor in
                guard let self, let history, self.activeProvider?.trackerWatchHistory === history else { return }
                self.observeWatchHistory()
                guard var detail = self.state.value, let provider = self.activeProvider else { return }
                self.watchChangeCount &+= 1
                detail.serverResumeEpisode = nil
                if history.enabled {
                    detail.children = detail.children.map(history.project)
                    for season in self.seasonStates.values {
                        season.setEpisodes(season.episodes?.map(history.project))
                    }
                    self.episodeBadgeEnrichment.reset()
                    self.seasonEpisodeRosters.reset()
                }
                self.publish(detail)
                self.applyUnifiedWatchState()
                guard !self.seasonLoadingSuspended else { return }
                if history.enabled {
                    if detail.item.kind == .series, detail.childrenLoaded {
                        _ = await self.publishServerResumeEpisode(for: detail.item, provider: provider, sourceGeneration: self.sourceGeneration)
                    }
                } else {
                    await self.refreshAfterReturn()
                }
            }
        }
    }

    /// Metadata-only trailer links. No scraping, extraction, or YouTube probes.
    public static let defaultOnlineTrailerResolver: OnlineTrailerResolving = { item in
        await OnlineTrailerSource.trailers(for: item)
    }

    /// Playback availability belongs to YouTube after the external handoff.
    public static let defaultPlayableVideoIDResolver: PlayableTrailerResolving = { candidates in
        candidates.first { MediaItem.youTubeVideoID(fromURL: $0) == $0 }
    }

    /// Env-gated (`SCRUB_DIAG=1`) stdout tracer for trailer-source resolution,
    /// mirroring the `PLZSEEK` capture pattern so a network-paired Apple TV can be
    /// watched via `devicectl --console`. Zero-cost when unset.
    private static let trailerDiagEnabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["SCRUB_DIAG"] == "1" || env["SEEK_DIAG"] == "1"
    }()
    private static func trailerDiag(_ message: String) {   // l10n:content — diagnostic log text
        guard trailerDiagEnabled else { return }
        FileHandle.standardOutput.write(Data(("PLZTRAIL " + message + "\n").utf8))
    }

    /// Cancels every piece of owned background work so no detached/async task can
    /// outlive the view model. The view's `onDisappear` already calls
    /// ``suspendEnrichment()``, but a view model torn down without that hook
    /// (navigation pop under memory pressure, a unit test that just lets the
    /// instance fall out of scope) would otherwise leak its in-flight tasks —
    /// they keep occupying the cooperative pool, fire state mutations after the
    /// page is gone, and in tests outlive the case and trip the simulator
    /// watchdog. `Task.cancel()` is safe to call from this non-isolated `deinit`.
    deinit {
        enrichmentTask?.cancel()
        streamProbeTask?.cancel()
        crossServerDiscoveryTask?.cancel()
        alternateSourceEnrichmentTask?.cancel()
        snapshotRestoreTask?.cancel()
        serverRatingsTask?.cancel()
        relatedTitlesTask?.cancel()
        deferredExtrasTask?.cancel()
        pendingSnapshotWrite?.cancel()
        seasonLoads.values.forEach { $0.task?.cancel() }
    }

    /// Keep the page and explicit selections mounted, but never reuse enriched
    /// text as native input after changing language.
    public func updateMetadataLanguage(
        _ language: String,
        resolver: (@Sendable (MediaItem) async -> MetadataEnrichment)? = nil
    ) {
        let language = Locale.canonicalLanguageIdentifier(from: language)
        guard language != metadataLanguage else { return }
        interruptedLanguageSeasonIDs.formUnion(seasonLoads.keys)
        suspendEnrichment()
        let retainedOverviews = listEvidence.overviews
        invalidateSourceOperations(preservingSeriesSelection: true)
        for (seasonID, previous) in retainedOverviews {
            guard let state = seasonStates[seasonID], var episodes = state.liveEpisodes else { continue }
            if !previous.filledEpisodeIDs.isEmpty {
                for index in episodes.indices where previous.filledEpisodeIDs.contains(episodes[index].id) {
                    episodes[index].overview = nil
                    episodes[index].metadataProvenance[.overview] = nil
                }
                state.setEpisodes(episodes)
            }
            listEvidence.overviews[seasonID] = .init(revision: UUID())
        }
        metadataLanguage = language
        artworkSourceIsReady = false
        if let resolver {
            detailMetadataResolver = { item, _ in await resolver(item) }
        }
        if usesDefaultExternalMetadataResolver {
            externalMetadataResolver = {
                await ExternalTitleMetadataResolver.shared.resolve(
                    item: $0, regionCode: $1, language: language
                )
            }
        }
        if isDiscoveryItem, let discoverySeed {
            publish(Detail(item: discoverySeed, children: []))
        } else if var detail = state.value, let nativeDetailItem,
                  nativeDetailItem.id == activeItemID,
                  nativeDetailItem.sourceAccountID == activeSourceAccountID {
            detail.item = tagged(nativeDetailItem)
            publish(detail)
        } else {
            state = .loading
        }
    }

    /// The appearance load, rerun when a pushed page pops back. A page whose load
    /// finished for this source is kept; after a watch change it runs the return
    /// refresh instead of the full load.
    public func loadIfNeeded() async {
        let start = Date()
        var action = "keep"
        defer { HandoffDiagnostics.emit("detail APPEAR action=\(action) took=\(HandoffDiagnostics.ms(start))") }
        guard case .loaded = state, completedLoadSource == currentLoadSource else {
            action = "load"
            await load()
            return
        }
        guard refreshedWatchChangeCount != watchChangeCount else { return }
        action = "refresh"
        await refreshAfterReturn()
    }

    private var currentLoadSource: CompletedLoadSource {
        CompletedLoadSource(generation: sourceGeneration, itemID: activeItemID, accountID: activeSourceAccountID)
    }

    public func load() async {
        guard !Task.isCancelled else { return }
        completedLoadSource = nil
        enrichmentSuspendedDuringLoad = false
        openingSeasonPrefetchID = nil
        let loadWatchChangeCount = watchChangeCount
        seasonLoadingSuspended = false
        defer { isResolvingOpening = false }
        var openingItem: MediaItem?
        if let openingResolver {
            let generation = sourceGeneration
            let account = activeSourceAccountID
            let itemID = activeItemID
            isResolvingOpening = true
            hasPaintedFreshDetail = false
            startSnapshotRestore()
            do {
                let resolved = try await openingResolver()
                guard !Task.isCancelled,
                      isCurrentSource(generation: generation, itemID: itemID, accountID: account) else { return }
                let sameSource = resolved.item.id == itemID && resolved.item.sourceAccountID == account
                invalidateSourceOperations(preservingSeriesSelection: sameSource)
                activeProvider = resolved.provider
                activeItemID = resolved.item.id
                activeSourceAccountID = resolved.item.sourceAccountID
                initialSources = resolved.sources
                rejectedSourceIDs.formUnion(resolved.item.rejectedSourceIDs)
                sources.removeAll { rejectedSourceIDs.contains($0.id) }
                self.openingResolver = nil
                openingItem = resolved.item
                publish(Detail(
                    item: resolved.item, children: [],
                    serverResumeEpisode: resolved.provider.trackerWatchHistory?.enabled == true ? nil : resolved.resumeEpisode
                ))
            } catch {
                isResolvingOpening = false
                guard !Task.isCancelled, !(error is CancellationError),
                      isCurrentSource(generation: generation, itemID: itemID, accountID: account) else { return }
                let failure = error as? AppError ?? .unknown("")
                guard failure != .cancelled else { return }
                PlozzLog.app.error("Detail opening resolution failed")
                let canKeepCachedDetail: Bool
                switch failure {
                case .serverUnreachable, .rateLimited: canKeepCachedDetail = true
                default: canKeepCachedDetail = error is URLError
                }
                if canKeepCachedDetail {
                    await snapshotRestoreTask?.value
                    guard !Task.isCancelled,
                          isCurrentSource(generation: generation, itemID: itemID, accountID: account) else { return }
                    if let detail = state.value,
                       detail.item.id == itemID, detail.item.sourceAccountID == account,
                       detail.childrenLoaded || [.movie, .episode, .video].contains(detail.item.kind) {
                        if resolvedTrailers.isLoading { resolvedTrailers = .failed(failure) }
                        artworkSourceIsReady = true
                        reconcileSeriesSelection()
                        return
                    }
                }
                snapshotRestoreTask?.cancel()
                state = .failed(failure)
                return
            }
        }
        if isDiscoveryItem {
            let generation = sourceGeneration
            let adoptedLibrarySource = await loadDiscoveryDetail()
            guard !Task.isCancelled,
                  sourceGeneration == generation || adoptedLibrarySource else { return }
            if isDiscoveryItem { return }
        }
        alternateSourceEnrichmentTask?.cancel()
        alternateSourceEnrichmentTask = nil
        enrichmentTask?.cancel()
        enrichmentTask = nil
        crossServerDiscoveryTask?.cancel()
        crossServerDiscoveryTask = nil
        hasPaintedFreshDetail = false

        // A Plex watchlist / Discover open loads with a global Discover id even
        // though the identity index resolved the real library copy into
        // initialSources; adopt that library id up front so the fetches below run
        // against the real library item, not the Discover id (which has no
        // children). Handles the single-library-copy case that the multi-source
        // locality retarget below doesn't.
        adoptLibraryItemIDForActiveAccountIfNeeded()
        guard let loadProvider = activeProvider else {
            PlozzLog.app.error("Library detail has no active media source")
            state = .failed(.unauthorized)
            return
        }
        let loadItemID = activeItemID
        let loadAccountID = activeSourceAccountID
        let loadSourceGeneration = sourceGeneration
        func isCurrent() -> Bool {
            isCurrentSource(
                generation: loadSourceGeneration,
                itemID: loadItemID,
                accountID: loadAccountID
            )
        }
        resumeResolution.isResolving = true
        isResolvingOpening = false
        defer {
            if isCurrent() {
                resumeResolution.isResolving = false
                reconcileSeriesSelection()
            }
        }
        if let interactive = loadProvider as? any InteractiveBrowseActivityReporting {
            await interactive.noteInteractiveBrowseActivity()
        }
        guard !Task.isCancelled, isCurrent() else { return }

        // Stale-while-revalidate restore, RACED OFF THE CRITICAL PATH. The snapshot
        // read used to be the FIRST await in load() — so a disk-contended read (the
        // cache I/O queue saturated by other pages' snapshot writes) blocked the
        // live `provider.item(id:)` fetch from even starting, leaving the page blank
        // for as long as the read was starved. Now the read runs in its own task: it
        // paints the cached hero/seasons/picker only if it arrives before fresh
        // detail and never downgrades a fresher render, while the live fetch below
        // proceeds immediately and drives first paint regardless of the cache.
        startSnapshotRestore()

        // Cold open (no seeded hero) shows a spinner immediately instead of blank.
        if state.value == nil { state = .loading }
        if let seed = state.value?.item {
            relatedTitlesLoader?.prepareRecommendations(for: seed)
        }
        var startedRelated = false
        var finishedLoad = false
        defer {
            if !startedRelated, isCurrent() { relatedTitlesLoader?.cancelRecommendationPreparation() }
        }
        do {
            let redirected: (item: MediaItem, preselectedSeasonID: String?)
            if let openingItem {
                guard !Task.isCancelled, isCurrent() else { return }
                redirected = await redirectingSeasonToSeries(openingItem, using: loadProvider)
            } else {
                redirected = try await fetchAndRedirectItem(id: loadItemID, using: loadProvider)
            }
            guard !Task.isCancelled, isCurrent() else { return }
            if let seasonID = redirected.preselectedSeasonID {
                preselectedSeasonID = seasonID
            }
            captureSeriesContext(from: redirected.item)
            // Immutable snapshot so the concurrent async-lets below capture a
            // Sendable value (Swift 6 strict-concurrency forbids capturing
            // mutated `var`s into concurrently-executing code).
            let item = Self.preservingConfirmedStreamFacts(
                in: redirected.item,
                from: state.value?.item
            )
            let taggedItem = tagged(item)
            nativeDetailItem = taggedItem
            // The full item establishes the preferred artwork source.
            artworkSourceIsReady = true
            // Cast and the rest of the external metadata are their own network round
            // trip. Running them here — concurrent with the children fetch and the
            // opening season's episode prefetch — means the page settles with cast in
            // place. They used to start only after children, resume and ratings, which
            // is why the cast row arrived visibly later than the rest of the page.
            startDetailMetadataEnrichment(for: item, sourceGeneration: loadSourceGeneration)

            if item.kind == .collection {
                publish(Detail(
                    item: taggedItem,
                    children: state.value?.children ?? [],
                    collectionMembersState: .loading
                ))
                hasPaintedFreshDetail = true
                await retryCollectionMembers()
                return
            }

            // Container kinds (series/season/folder/collection) have children
            // to list; leaf items (movies, episodes, videos) don't.
            let needsChildren: Bool
            switch item.kind {
            case .series, .season, .folder, .collection: needsChildren = true
            default: needsChildren = false
            }

            // Publish the full-detail hero IMMEDIATELY so first paint isn't gated
            // on the children round-trip. This also replaces any lighter seeded
            // list item with the richer fetched one in place (same identity ⇒ no
            // flicker). For container kinds the children rail starts empty and
            // fills in below; for leaf kinds the empty list is final.
            if needsChildren {
                // Containers (series/season/folder/collection): publish the
                // full-detail hero IMMEDIATELY (carrying whatever children we have
                // already — usually none on a cold open) so the hero backdrop,
                // title logo and overview are NOT gated on the children round-trip.
                // A remote server with a large episode list (e.g. a long anime
                // series on someone else's Jellyfin) could otherwise leave the hero
                // blank for many seconds while `children(of:)` runs. SeriesDetailView
                // re-latches its selected season + episodes + Play target via
                // `.task(id: seasons.map(\.id))` the moment the children arrive —
                // exactly as it already does for a seeded open — so an empty-children
                // first paint is safe and never strands the season picker.
                let seededChildren = state.value?.children ?? []
                publish(Detail(
                    item: taggedItem,
                    children: seededChildren,
                    childrenLoaded: state.value?.childrenLoaded ?? false,
                    childrenLoadFailed: state.value?.childrenLoadFailed ?? false,
                    upcomingSchedule: state.value?.upcomingSchedule,
                    serverResumeEpisode: serverResumeEpisode
                ))
                hasPaintedFreshDetail = true
                seedSources(from: taggedItem)
                startStreamProbeEnrichment(
                    for: item,
                    provider: loadProvider,
                    sourceGeneration: loadSourceGeneration
                )
                // Speculative discovery (cross-server picker + alternate-source
                // watch-state) runs as a CANCELLABLE unit that `load()` does NOT
                // await — so navigating away cancels it instead of letting the
                // multi-server search fan-out starve the next page's `provider.item`.
                startSpeculativeEnrichment(for: item)
                loadRelatedTitles(for: taggedItem)
                startedRelated = true
                // Publish seasons and resume independently. Explicit episode/season
                // entries can browse immediately; SeriesEpisodeEntry owns the
                // resume gate for entries without an explicit selection.
                async let resumeTask: Bool = publishServerResumeEpisode(
                    for: item, provider: loadProvider,
                    sourceGeneration: loadSourceGeneration
                )
                let listing = await fetchChildren(loadProvider, of: item.id)
                guard !Task.isCancelled, isCurrent() else { return }
                let fetchedChildren = listing?.items ?? []
                listEvidence.children = listing?.evidence ?? .unknown
                publish(Detail(
                    item: tagged(state.value?.item ?? taggedItem),
                    children: fetchedChildren.map(tagged),
                    childrenLoaded: true,
                    childrenLoadFailed: listing == nil,
                    upcomingSchedule: state.value?.upcomingSchedule,
                    serverResumeEpisode: serverResumeEpisode
                ))
                // Opening a series is three serial server round-trips: the item, its
                // season list, then the chosen season's episodes. The third does not
                // have to wait for the view to publish a season selection, so start it
                // here for the season this page will open on (the resume season when
                // the server reports one, otherwise the first season). The rail's own
                // `loadEpisodes` then finds the episodes already in hand instead of
                // starting a second request behind the first. Fire-and-forget: it must
                // not hold up the publish above, and a superseded page cancels it via
                // the generation checks inside `loadEpisodes`.
                if prefetchesOpeningSeason,
                   let openingSeasonID = DetailOpeningSelection.openingSeasonID(
                    children: fetchedChildren,
                    resumeSeasonID: serverResumeEpisode?.seasonID
                ) {
                    openingSeasonPrefetchID = openingSeasonID
                    startOpeningSeasonPrefetch(openingSeasonID)
                }
                // Deliberately after the state publish: the schedule is decoration,
                // and must never hold up the page. Cache read first (instant), then
                // a background refresh that repaints only if it finds something new.
                loadUpcomingSchedule(for: taggedItem)
                persistSnapshot()
                let resumeLoaded = await resumeTask
                guard !Task.isCancelled, isCurrent() else { return }
                // Trailers and ordinary enrichment remain on the existing load
                // path. Optional server ratings run independently of completion.
                await runTrailersAndRatings(
                    for: item,
                    children: fetchedChildren,
                    provider: loadProvider,
                    sourceGeneration: loadSourceGeneration
                )
                // A failed season list or resume lookup is published as empty; a
                // later reveal retries it rather than keeping that page.
                finishedLoad = listing != nil && resumeLoaded
            } else {
                // Leaf kinds (movie/episode/video): the hero IS the content, so
                // publish it immediately, then load trailers/ratings off the
                // critical path of first paint.
                publish(Detail(
                    item: taggedItem,
                    children: [],
                    childrenLoaded: true,
                    upcomingSchedule: state.value?.upcomingSchedule
                ))
                hasPaintedFreshDetail = true
                seedSources(from: taggedItem)
                startStreamProbeEnrichment(
                    for: item,
                    provider: loadProvider,
                    sourceGeneration: loadSourceGeneration
                )
                persistSnapshot()
                // See container branch: speculative discovery is cancellable and
                // NOT awaited (a navigate-away drops it). Trailers retain their
                // existing load path; optional server ratings never hold it open.
                startSpeculativeEnrichment(for: item)
                // A film has related titles too. This sat only in the container
                // branch above, so the row simply never loaded on a movie page —
                // it looked like a matching failure and was a missing call.
                loadRelatedTitles(for: taggedItem)
                startedRelated = true
                await runTrailersAndRatings(
                    for: item,
                    children: [],
                    provider: loadProvider,
                    sourceGeneration: loadSourceGeneration
                )
                finishedLoad = true
            }
        } catch is CancellationError {
            // Back-button during load: leave whatever state we already published
            // (seeded hero, full hero, or .loading) — never flash a failure for a
            // clean cancel.
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            let failure = error as? AppError ?? .unknown("")
            guard failure != .cancelled else { return }
            PlozzLog.app.error("Library detail request failed")
            if resolvedTrailers.isLoading { resolvedTrailers = .failed(failure) }
            guard var detail = state.value else {
                state = .failed(failure)
                return
            }
            let isSeriesEntry = detail.item.kind == .series
                || detail.item.kind == .season
                || (detail.item.kind == .episode && detail.item.id != loadItemID)
            if isSeriesEntry, !detail.childrenLoaded {
                // A show/episode seed without its season list is not a usable
                // detail page: keeping it loaded leaves the browser spinning.
                snapshotRestoreTask?.cancel()
                state = .failed(failure)
            } else if detail.item.kind == .collection {
                detail.collectionMembersState = .failed(failure)
                publish(detail)
            }
            switch failure {
            case .serverUnreachable, .rateLimited:
                artworkSourceIsReady = state.value != nil
            default:
                if error is URLError { artworkSourceIsReady = state.value != nil }
            }
        }
        for seasonID in interruptedLanguageSeasonIDs.sorted() {
            guard !Task.isCancelled, isCurrent() else { return }
            await loadEpisodes(for: seasonID)
            guard !Task.isCancelled, isCurrent() else { return }
            interruptedLanguageSeasonIDs.remove(seasonID)
        }
        if finishedLoad, !enrichmentSuspendedDuringLoad, !Task.isCancelled, isCurrent() {
            completedLoadSource = currentLoadSource
            refreshedWatchChangeCount = max(refreshedWatchChangeCount, loadWatchChangeCount)
        }
    }


    /// An index miss is not proof of absence: a cold or capped catalogue can miss
    /// a title that a targeted server search finds immediately (issue #33).
    @discardableResult
    private func resolveDiscoveryLibrarySource() async -> Bool {
        guard let seed = state.value?.item,
              seed.kind == .movie || seed.kind == .series,
              let resolver = crossServerSourceResolver else { return false }
        let generation = sourceGeneration
        let resolved = await resolver(seed)
        guard !Task.isCancelled,
              isDiscoveryItem,
              sourceGeneration == generation,
              state.value?.item.id == seed.id else { return false }

        rejectedSourceIDs.formUnion(resolved.rejectedSourceIDs)
        let availableSources = resolved.sources.compactMap { source -> MediaSourceRef? in
            guard !rejectedSourceIDs.contains(source.id) else { return nil }
            guard source.kind == nil || source.kind == seed.kind,
                  let provider = alternateProviderResolver(source.accountID) else { return nil }
            var source = source
            source.locality = provider.connectionLocality
            return source
        }
        var candidate = seed
        candidate.sources = availableSources
        candidate.rejectedSourceIDs = rejectedSourceIDs
        let selection = DetailOpenEnvironment.initialSourceSelection(
            for: candidate, isDiscovery: false, libraryOrigin: nil,
            identitySources: { _ in [] },
            sourceLocality: { alternateProviderResolver($0)?.connectionLocality },
            sourceIsAvailable: { alternateProviderResolver($0) != nil }
        )
        guard let selected = selection.selected,
              let provider = alternateProviderResolver(selected.accountID) else {
            PlozzLog.app.info("Detail ownership probe: no active library source id=\(seed.id)")
            return false
        }

        invalidateSourceOperations()
        activeProvider = provider
        activeItemID = selected.itemID
        activeSourceAccountID = selected.accountID
        initialSources = selection.sources
        var owned = seed.selectingSource(selected)
        owned.sources = selection.sources
        owned.rejectedSourceIDs = rejectedSourceIDs
        owned.availability = nil
        owned.downloadProgress = nil
        owned.hasRequestDownloadActivity = nil
        publish(Detail(item: owned, children: []))
        isDiscoveryItem = false
        reconcileSeriesSelection()
        PlozzLog.app.info(
            "Detail ownership probe: resolved library source id=\(seed.id) libraryID=\(selected.itemID)"
        )
        return true
    }

    /// Loads a synthetic external title without ever pretending its id belongs to
    /// a media server.
    private func loadDiscoveryDetail() async -> Bool {
        guard let seed = state.value?.item else {
            if state.value == nil { state = .empty }
            return false
        }

        let generation = sourceGeneration
        hasPaintedFreshDetail = false
        startSnapshotRestore()
        let resolver = externalMetadataResolver
        let region = availabilityRegionCode
        let metadata = Task { await resolver(seed, region) }
        defer { metadata.cancel() }
        return await withTaskCancellationHandler {
            if await resolveDiscoveryLibrarySource() { return true }
            guard !Task.isCancelled, sourceGeneration == generation else { return false }
            // Seerr seeds already have an exact identity. Don't wait for unrelated
            // artwork and availability providers to reveal their trailer.
            async let status: Void = seed.requestTMDbID != nil ? refreshDiscoveryStatus() : ()
            let adopted = await applyDiscoveryMetadata(
                await metadata.value, seed: seed, generation: generation
            )
            if !adopted { await status }
            return adopted
        } onCancel: {
            metadata.cancel()
        }
    }

    private func applyDiscoveryMetadata(
        _ resolved: ExternalTitleMetadata, seed: MediaItem, generation: UInt64
    ) async -> Bool {
        let enrichedSeed = Self.applying(resolved.enrichment, to: seed)
        guard !Task.isCancelled,
              sourceGeneration == generation,
              case var .loaded(detail) = state,
              detail.item.id == seed.id else { return false }

        detail.item = Self.applying(
            resolved.enrichment,
            to: detail.item
        )
        detail.externalAvailability =
            resolved.availability.isEmpty ? nil : resolved.availability
        detail.childrenLoaded = true
        publish(detail)
        hasPaintedFreshDetail = true
        if seed.providerIDs != detail.item.providerIDs, await resolveDiscoveryLibrarySource() {
            return true
        }
        guard !Task.isCancelled, sourceGeneration == generation else { return false }
        artworkSourceIsReady = true
        // Discovery titles (AniList/Seerr/watchlist entries with no library item)
        // take this path instead of `load()`, and this path never wrote a snapshot.
        // TV and film pages therefore reopened from cache while an anime page
        // painted placeholders on every visit. Persist here as well, and again after
        // the optional ratings/trailer work below adds anything worth keeping.
        persistSnapshot()

        // Request status cannot establish artwork ownership or hold its first paint.
        async let status: Void = seed.requestTMDbID == nil ? refreshDiscoveryStatus() : ()
        let enriched = detail.item
        if enriched.kind == .series {
            loadUpcomingSchedule(for: enriched)
        }
        loadRelatedTitles(for: enriched)
        async let ratings = ratingsProvider.ratings(for: enrichedSeed)
        async let trailer: Void = loadDiscoveryTrailer(
            for: enriched,
            sourceGeneration: generation
        )
        let externalRatings = await ratings
        if !externalRatings.isEmpty,
           !Task.isCancelled,
           sourceGeneration == generation,
           case var .loaded(latest) = state,
           latest.item.id == enriched.id,
           !latest.item.usesProviderRatings {
            latest.item.ratings =
                latest.item.ratings.mergedWithAuthoritative(externalRatings)
            publish(latest)
        }
        await trailer
        await status
        persistSnapshot()
        return false
    }

    private static func applying(
        _ enrichment: MetadataEnrichment,
        to item: MediaItem
    ) -> MediaItem {
        var copy = DetailMetadataResolver.applying(
            enrichment, to: item, refreshExternalText: true, isDiscoverySeed: true
        )
        if copy.overview?.isEmpty != false, let overview = enrichment.overview {
            copy.overview = overview.value
            copy.metadataProvenance.set(overview, for: .overview)
        }
        if copy.genres.isEmpty, let genres = enrichment.genres {
            copy.genres = genres.value
            copy.metadataProvenance.set(genres, for: .genres)
        }
        if copy.taglines.isEmpty, let tagline = enrichment.tagline {
            copy.taglines = [tagline.value]
            copy.metadataProvenance.set(tagline, for: .taglines)
        }
        if copy.posterURL == nil, let poster = enrichment.posterURL {
            copy.posterURL = poster.value
            copy.metadataProvenance.set(poster, for: .posterURL)
        }
        if copy.logoURL == nil, let logo = enrichment.logoURL {
            copy.logoURL = logo.value
            copy.metadataProvenance.set(logo, for: .logoURL)
        }
        // Only when the page has NO backdrop at all.
        //
        // The hero draws `heroBackdropURL ?? backdropURL`, so filling the hero slot
        // on an item that already had a plain backdrop replaced an image the viewer
        // was already looking at — the background visibly swapping a second after
        // the page opened. Filling an empty slot is enrichment; outranking what is
        // on screen is a contradiction, and this layer only does the former.
        if copy.heroBackdropURL == nil,
           copy.backdropURL == nil,
           let backdrop = enrichment.detailBackdrop {
            copy.heroBackdropURL = backdrop.value
            copy.metadataProvenance.set(backdrop, for: .detailBackdrop)
        }
        for (key, value) in enrichment.externalIDs
        where copy.providerIDs[key] == nil {
            copy.providerIDs[key] = value.value
            copy.metadataProvenance.set(
                value,
                for: .providerID(key)
            )
        }
        return copy
    }

    private func loadDiscoveryTrailer(
        for item: MediaItem,
        sourceGeneration: UInt64
    ) async {
        guard !Task.isCancelled, isStillLoaded(item, sourceGeneration: sourceGeneration) else { return }
        let policy = trailerPolicy
        let generation = beginTrailerLoad()
        defer { finishTrailerLoad(generation, sourceGeneration: sourceGeneration) }
        func isCurrent() -> Bool {
            isCurrentTrailerLoad(generation, policy: policy, item: item, sourceGeneration: sourceGeneration)
        }
        guard policy.allowsYouTube, isCurrent(), discoveryTrailer == nil else { return }
        if let cached = trailerCache.outcome(for: item.id) {
            switch cached {
            case .working(let id): surfaceTrailer(videoID: id, for: item)
            case .none: trailers = []
            }
            return
        }
        if Self.trailerMetadataDwellNanos > 0 {
            try? await Task.sleep(
                nanoseconds: Self.trailerMetadataDwellNanos
            )
        }
        guard isCurrent(), discoveryTrailer == nil else { return }
        let candidates = orderedUnique(
            await onlineTrailerResolver(item)
                .compactMap(\.youTubeTrailerVideoID)
        )
        guard isCurrent() else { return }
        let workingID = await playableVideoIDResolver(candidates)
        guard isCurrent() else { return }
        if let workingID {
            surfaceTrailer(videoID: workingID, for: item)
            trailerCache.record(.working(workingID), for: item.id)
        } else {
            trailers = []
            trailerCache.record(.none, for: item.id)
        }
    }

    /// Refreshes a discovery (Seerr) title's request/availability + download
    /// progress from Seerr on (re)open, so a title requested in an earlier visit
    /// shows "Requested"/"Downloading" rather than a stale "Request" seeded from
    /// the search result. The seeded item is kept untouched on any failure, and the
    /// state is only republished when something actually changed (no needless
    /// re-render / focus churn).
    private func refreshDiscoveryStatus() async {
        guard let requestedItem = state.value?.item else {
            if state.value == nil { state = .empty }
            return
        }
        let generation = sourceGeneration
        guard let discoveryStatusRefresh,
              let status = await discoveryStatusRefresh(requestedItem),
              !Task.isCancelled,
              isDiscoveryItem,
              sourceGeneration == generation
        else { return }
        // Re-read after the await. Rich metadata, cast, ratings and release facts
        // can land while Seerr is responding; rebuilding from the pre-await item
        // would erase all of them.
        guard case var .loaded(latest) = state, latest.item.id == requestedItem.id else { return }
        if discoveryTrailer?.youTubeTrailerVideoID != status.youTubeTrailerVideoID {
            discoveryTrailer = status.youTubeTrailerVideoID.map { externalTrailer(videoID: $0, for: latest.item) }
        }
        guard latest.item.availability != status.status
                || latest.item.downloadProgress != status.downloadProgress
                || latest.item.hasRequestDownloadActivity != status.hasDownloadActivity else {
            return
        }
        latest.item.availability = status.status
        latest.item.downloadProgress = status.downloadProgress
        latest.item.hasRequestDownloadActivity = status.hasDownloadActivity
        publish(latest)
    }

    /// Public entry so the detail view can poll a discovery title's live Seerr
    /// status (request/download state) while it's on screen — keeping the hero
    /// CTA in sync as a request progresses, mirroring the Home hero's poll.
    public func refreshDiscoveryStatusNow() async {
        guard isDiscoveryItem else { return }
        await refreshDiscoveryStatus()
    }

    /// Fetches `loadItemID` and redirects a season to its series. A season whose
    /// parent is already known from `initialItem` loads the series directly,
    /// skipping the serial `provider.item(id: seasonID)` round trip.
    private func fetchAndRedirectItem(
        id loadItemID: String,
        using provider: any MediaProvider
    ) async throws -> (item: MediaItem, preselectedSeasonID: String?) {
        if sourceGeneration == 0, let redirect = initialSeasonRedirect, loadItemID == redirect.seasonID {
            do {
                let parent = try await provider.item(id: redirect.seriesID)
                if parent.kind == .series { return (parent, redirect.seasonID) }
            } catch let error where error is CancellationError || (error as? AppError) == .cancelled {
                throw error
            } catch {
                // The direct parent lookup failed; fall back to the season item.
            }
        }
        let fetched = try await provider.item(id: loadItemID)
        guard !Task.isCancelled else { throw CancellationError() }
        return await redirectingSeasonToSeries(fetched, using: provider)
    }

    /// A season must never render a page of its own. When the fetched item is a
    /// season with a resolvable parent series, transparently swap it for that
    /// series (remembering the season in `preselectedSeasonID` so the series page
    /// opens on it). Returns the item unchanged for non-seasons, or when the
    /// parent series can't be resolved. This guarantees that tapping a season
    /// anywhere — Recently Added, Search, a deep link — lands on the rich series
    /// page, never a standalone season page.
    private func redirectingSeasonToSeries(
        _ item: MediaItem,
        using provider: any MediaProvider
    ) async -> (item: MediaItem, preselectedSeasonID: String?) {
        guard item.kind == .season,
              let seriesID = item.seriesID,
              let series = try? await provider.item(id: seriesID), series.kind == .series else {
            return (item, nil)
        }
        return (series, item.id)
    }

    /// Already-loaded episodes for `seasonID`, or `nil` if not yet fetched.
    public func episodes(for seasonID: String) -> [MediaItem]? {
        seasonState(for: seasonID).episodes
    }

    /// `seasonID`'s episodes from a live fetch, or `nil` while only a bounded
    /// snapshot (or nothing, or a failure) is known. Automatic choices such as
    /// the next episode to play must not act on a truncated snapshot.
    public func liveEpisodes(for seasonID: String) -> [MediaItem]? {
        seasonState(for: seasonID).liveEpisodes
    }

    /// A virtual season is a folder, not a missing episode. Only promote it for
    /// library actions when this source's episode listing proves it has media.
    public func seriesLibraryChildren(for detail: Detail, requiringPlayableEpisodes: Bool = false) -> [MediaItem] {
        guard !isDiscoveryItem, detail.item.kind == .series else { return [] }
        return detail.children.compactMap { child in
            if child.kind == .episode {
                return SeasonEpisodeList.isLibraryEpisode(child, of: detail.item) ? child : nil
            }
            guard child.kind == .season else { return nil }
            if child.locallyValidatedPlayableSource && !requiringPlayableEpisodes { return child }
            guard seasonLoadState(for: child.id).authoritativeEpisodes?.contains(where: {
                SeasonEpisodeList.isLibraryEpisode($0, of: detail.item)
                    && ($0.seasonID == nil || $0.seasonID == child.id)
            }) == true else { return nil }
            var season = child
            season.locallyValidatedPlayableSource = true
            return season
        }
    }

    public func episodeRailEvidence(for series: MediaItem, seasonID: String?) -> EpisodeRailDiagnostic.List? {
        guard activeProvider?.kind == .jellyfin, state.value?.item.id == series.id,
              series.sourceAccountID == activeSourceAccountID else { return nil }
        if let seasonID, seasonState(for: seasonID).episodes != nil {
            return listEvidence.seasons[seasonID] ?? .unknown
        }
        return seasonID == nil ? listEvidence.children : .unknown
    }

    /// How much a season's episode list can be trusted.
    ///
    /// ``episodes(for:)`` returns the cached array either way, which is right for
    /// rendering — an empty rail is an empty rail. But anything *deciding* from
    /// that emptiness (which episode to resume, whether a show has been started)
    /// must not act on a dropped request as though the season were genuinely
    /// empty, or one bad moment on the network pins the wrong answer for as long
    /// as the page stays open.
    public func seasonLoadState(for seasonID: String) -> SeasonLoadState {
        seasonState(for: seasonID).loadState
    }

    /// The complete canonical metadata roster state for a numbered season.
    ///
    /// This is deliberately independent of ``seasonEpisodes``: roster entries can
    /// describe missing or unaired episodes and are never playable library items.
    public func seasonEpisodeRosterState(
        for seasonNumber: Int
    ) -> SeasonEpisodeRosterLoadState {
        seasonEpisodeRosters.state(for: seasonNumber)
    }

    /// Starts the SPECULATIVE off-critical-path enrichment for `item` as
    /// cancellable work: cross-server server-picker discovery and alternate-source
    /// watch-state. Crucially `load()` does NOT await this — so navigating away
    /// (which cancels via ``suspendEnrichment()``) drops the multi-server search
    /// fan-out the instant the user leaves, instead of letting it run to
    /// completion and starve the next page's `provider.item` for the cooperative
    /// thread pool.
    ///
    /// Trailers and external ratings are NOT started here: those resolve on the
    /// awaited `load()` path (see ``runTrailersAndRatings(for:)``) so that opening
    /// a detail deterministically populates its Trailer button and rating badges,
    /// while this speculative discovery stays decoupled and droppable.
    private func startSpeculativeEnrichment(for item: MediaItem) {
        enrichmentItem = item
        enrichmentComplete = false
        enrichmentTask?.cancel()
        crossServerDiscoveryTask?.cancel()
        alternateSourceEnrichmentTask?.cancel()
        let taggedItem = tagged(item)
        enrichmentTask = Task(priority: .utility) { [weak self] in
            // Umbrella dwell gate: opening a page and immediately leaving (the
            // navigation-churn pattern) must fire ZERO speculative enrichment —
            // no cross-server search fan-out, no alternate-source fetch, no
            // JavaScriptCore trailer extraction. All of that is work for a page the
            // user is actually looking at, not one they're tapping through. A short
            // cancellable wait here means a sub-second open→back does nothing at
            // all; the first-paint detail (driven by load(), not this task) has
            // already shown. Cancelled by suspendEnrichment on navigate-away.
            // Skipped entirely (not merely zero-length) under tests so enrichment
            // is deterministic with no spurious suspension point.
            if Self.enrichmentDwellNanos > 0 {
                try? await Task.sleep(nanoseconds: Self.enrichmentDwellNanos)
                guard !Task.isCancelled else { return }
            }
            // Bump the GLOBAL enrichment generation: opening this page makes every
            // older page's still-in-flight discovery/alternate work stale, so the
            // scheduler drops it BEFORE it touches the network. This is what stops
            // rapid tap-through from piling a dozen cross-server search fan-outs
            // onto the small cooperative pool and freezing it (timeouts and
            // cancellation stop firing once the pool is saturated, so the flood
            // must be prevented at the source, not bounded after the fact).
            let token = await EnrichmentScheduler.shared.bumpGeneration()
            guard let self, !Task.isCancelled else { return }
            self.enrichmentGeneration = token
            self.startAlternateSourceEnrichment(primaryID: item.id)
            self.startCrossServerDiscovery(for: taggedItem)
            self.enrichmentComplete = true
        }
    }

    @ObservationIgnored private let inventoryOwnerID = UUID()

    public func playbackVersionsLoader(for item: MediaItem) -> MediaVersionInventoryLoader? {
        guard activeProvider?.playbackInventoryRequiresEnrichment == true,
              item.kind == .movie || item.kind == .episode,
              item.sourceAccountID == nil || item.sourceAccountID == activeSourceAccountID else { return nil }
        let generation = sourceGeneration
        let id = "\(inventoryOwnerID):\(generation):\(item.id)"
        return MediaVersionInventoryLoader(id: id) { [weak self] in
            guard let self, self.sourceGeneration == generation else { throw CancellationError() }
            return try await self.loadPlaybackVersions(for: item)
        }
    }

    /// Called only by explicit version selection or inventory retry, never by
    /// detail/episode presentation or its speculative enrichment.
    public func loadPlaybackVersions(for item: MediaItem) async throws -> [MediaVersion] {
        guard let provider = activeProvider,
              item.kind == .movie || item.kind == .episode,
              item.sourceAccountID == nil || item.sourceAccountID == activeSourceAccountID else {
            throw CancellationError()
        }
        let generation = sourceGeneration
        let rootID = activeItemID
        let accountID = activeSourceAccountID
        func isCurrent() -> Bool {
            !Task.isCancelled && isCurrentSource(generation: generation, itemID: rootID, accountID: accountID)
        }
        do {
            try Task.checkCancellation()
            let resolved = try await PlaybackPreparationDiagnostics.capture(
                provider: provider.kind, operation: .detailVersions
            ) {
                try await provider.playbackItem(id: item.id)
            }
            guard isCurrent(), state.value != nil else { throw CancellationError() }
            guard resolved.id == item.id, resolved.kind == item.kind,
                  resolved.sourceAccountID == nil || resolved.sourceAccountID == accountID else {
                PlaybackPreparationDiagnostics.identityFailure(
                    provider: provider.kind, operation: .detailVersions, expectedID: item.id,
                    expectedKind: item.kind, expectedAccountID: accountID, resolved: resolved
                )
                PlozzLog.playback.error("Detail version inventory did not match the requested source.")
                throw StreamingQualityError.sourceUnavailable
            }
            var inventory = resolved
            inventory.sourceAccountID = accountID
            inventory.sources = item.id == rootID ? sources : item.sources
            let discoveredSourceIDs = Set(inventory.sources.map(\.id))
            inventory = try await PlaybackVersionChoiceModel.resolvingAlternateInventories(
                in: inventory, provider: provider, isCurrent: isCurrent
            )
            guard isCurrent(), var detail = state.value else { throw CancellationError() }
            func updatingInventories(in references: [MediaSourceRef]) -> [MediaSourceRef] {
                references.compactMap { reference in
                    guard discoveredSourceIDs.contains(reference.id) else { return reference }
                    guard let updated = inventory.sources.first(where: { $0.id == reference.id }) else { return nil }
                    var reference = reference
                    reference.versions = updated.versions
                    reference.edition = updated.edition
                    return reference
                }
            }
            playbackInventoryState.noStreamItemIDs.remove(item.id)
            playbackInventoryState.authoritativeSourceIDs.subtract(discoveredSourceIDs)
            playbackInventoryState.authoritativeSourceIDs.formUnion(
                inventory.sources.filter {
                    $0.accountID == accountID && ($0.kind == nil || $0.kind == item.kind)
                }.map(\.id)
            )
            if item.id == rootID {
                detail.item.versions = resolved.versions
                if provider.kind == .jellyfin { detail.item.mediaInfo = resolved.mediaInfo }
                detail.item.filePresentationEvidence = resolved.filePresentationEvidence
                detail.item.sources = updatingInventories(in: detail.item.sources).map {
                    stampedPrimarySource($0, from: detail.item, preservingWatchState: true)
                }
                publish(detail)
                sources = updatingInventories(in: sources).map {
                    stampedPrimarySource($0, from: detail.item, preservingWatchState: true)
                }
                persistSnapshot()
                return DetailPlaybackSelection.versions(
                    for: detail.item, sources: sources, activeAccountID: accountID
                )
            }
            episodeBadgeEnrichment.store(inventory, authoritativeVersions: true)
            return DetailPlaybackSelection.versions(
                for: episodeWithEnrichedBadges(item), sources: inventory.sources, activeAccountID: accountID
            )
        } catch {
            guard isCurrent() else { throw CancellationError() }
            if (error as? StreamingQualityError) == .noStreams {
                playbackInventoryState.noStreamItemIDs.insert(item.id)
                if item.id == rootID, var detail = state.value {
                    detail.item.versions = []
                    if case let .resolved(revision) = detail.item.filePresentationEvidence {
                        detail.item.filePresentationEvidence = .catalog(revision)
                        detail.item.mediaInfo = nil
                    }
                    detail.item.sources = detail.item.sources.map {
                        stampedPrimarySource($0, from: detail.item, preservingWatchState: true)
                    }
                    publish(detail)
                    sources = sources.map {
                        stampedPrimarySource($0, from: detail.item, preservingWatchState: true)
                    }
                }
            }
            throw error
        }
    }

    /// Resolves trailers and ordinary enrichment concurrently on the awaited `load()`
    /// path. Server-provided ratings instead use an independently owned task,
    /// so a missing or slow response cannot hold loading open. Cancellable via the awaiting
    /// task: a navigate-away cancels `load()`, which cancels this mid-flight (the
    /// guards below bail) instead of letting trailer metadata / a ratings fetch
    /// run to completion on the next page's back. The heavy trailer extraction is
    /// additionally gated behind a cancellable dwell (see ``loadTrailers(for:)``)
    /// so rapid tap-through never pays it.
    private func runTrailersAndRatings(
        for item: MediaItem,
        children: [MediaItem],
        provider: any MediaProvider,
        sourceGeneration: UInt64
    ) async {
        async let trailersDone: Void = loadTrailers(
            for: item,
            provider: provider,
            sourceGeneration: sourceGeneration
        )
        async let ratingsDone: Void = enrichRatings(
            for: item,
            provider: provider,
            sourceGeneration: sourceGeneration
        )
        // Cast/metadata already started at item resolution (see
        // `startDetailMetadataEnrichment`); starting it here too would fetch it twice.
        let defersExtras = deferExtrasUntilActiveSeasonSettles(
            for: item, children: children, provider: provider, sourceGeneration: sourceGeneration
        )
        async let extrasDone: Void = {
            guard !defersExtras else { return }
            await loadExtras(
                for: item,
                children: children,
                provider: provider,
                sourceGeneration: sourceGeneration
            )
        }()
        // The early start is an overlap, not a detached fire-and-forget: the page
        // still settles only when the metadata it was waiting for has been applied.
        // Without awaiting it, `load()` returned before cast/studios arrived (so a
        // caller saw a half-enriched item), and cancelling `load()` no longer
        // cancelled the fetch, letting late crew publish onto a page that had gone.
        let metadata = detailMetadataTask
        await withTaskCancellationHandler {
            await metadata?.value
        } onCancel: {
            metadata?.cancel()
        }
        _ = await trailersDone
        _ = await ratingsDone
        _ = await extrasDone
    }

    /// Loads the active item's local extras. A series aggregates its own extras
    /// with season-owned extras, preserving parent/season order without crawling
    /// every episode. Episode-owned extras are requested only on Episode Info.
    private func loadExtras(
        for item: MediaItem,
        children: [MediaItem],
        provider: any MediaProvider,
        sourceGeneration: UInt64
    ) async {
        guard !Task.isCancelled, self.sourceGeneration == sourceGeneration else { return }
        extrasState = .loading

        let owners = [item] + (
            item.kind == .series
                ? children.filter { $0.kind == .season }
                : []
        )
        var results: [(Int, Result<[MediaExtra], AppError>)] = []
        let indexedOwners = Array(owners.enumerated())
        for batchStart in stride(from: 0, to: indexedOwners.count, by: 4) {
            guard !Task.isCancelled else { return }
            let batchEnd = min(batchStart + 4, indexedOwners.count)
            let batch = indexedOwners[batchStart..<batchEnd]
            let batchResults = await withTaskGroup(
                of: (Int, Result<[MediaExtra], AppError>).self,
                returning: [(Int, Result<[MediaExtra], AppError>)].self
            ) { group in
                for (index, owner) in batch {
                    group.addTask {
                        do {
                            return (
                                index,
                                .success(
                                    try await provider.extras(for: owner.id)
                                        .map { $0.attaching(to: owner) }
                                )
                            )
                        } catch let error as AppError {
                            return (index, .failure(error))
                        } catch is CancellationError {
                            return (index, .failure(.cancelled))
                        } catch {
                            return (index, .failure(.unknown(String(describing: error))))
                        }
                    }
                }
                var collected: [(Int, Result<[MediaExtra], AppError>)] = []
                for await result in group {
                    collected.append(result)
                }
                return collected
            }
            results.append(contentsOf: batchResults)
        }
        results.sort { $0.0 < $1.0 }

        guard !Task.isCancelled, isStillLoaded(item, sourceGeneration: sourceGeneration) else {
            return
        }

        let loaded = results.flatMap { _, result -> [MediaExtra] in
            guard case let .success(extras) = result else { return [] }
            return extras
        }
        if !loaded.isEmpty {
            let tagged = loaded.map { extra in
                guard let activeSourceAccountID else { return extra }
                return extra.taggingSource(activeSourceAccountID)
            }
            extrasState = .loaded(MediaExtra.ordered(tagged))
        } else if let failure = results.compactMap({ _, result -> AppError? in
            guard case let .failure(error) = result, error != .cancelled else { return nil }
            return error
        }).first {
            extrasState = .failed(failure)
        } else {
            extrasState = .empty
        }
    }

    public func retryExtras() async {
        guard let detail = state.value, let activeProvider else { return }
        cancelDeferredExtras()
        await loadExtras(
            for: detail.item,
            children: detail.children,
            provider: activeProvider,
            sourceGeneration: sourceGeneration
        )
    }

    /// Records the season a series page shows. Releases parked extras once that
    /// season has settled.
    public func setActiveSeason(_ id: String) {
        if activeSeasonID != id { activeSeasonID = id }
        if hasSettledActiveSeason() { releaseDeferredExtrasIfReady() }
    }

    /// Parks a series' extras until its active season's episodes settle.
    /// Returns whether they were parked.
    private func deferExtrasUntilActiveSeasonSettles(
        for item: MediaItem,
        children: [MediaItem],
        provider: any MediaProvider,
        sourceGeneration: UInt64
    ) -> Bool {
        guard item.kind == .series,
              children.contains(where: { $0.kind == .season }),
              !hasSettledActiveSeason() else { return false }
        pendingExtrasContext = DeferredExtrasContext(
            item: item, children: children, provider: provider, sourceGeneration: sourceGeneration
        )
        extrasDeferred = true
        return true
    }

    /// A live answer (episodes or a failure) for the active season, or for any
    /// season before the page names one. A snapshot alone doesn't count.
    private func hasSettledActiveSeason() -> Bool {
        func settled(_ state: SeasonEpisodesState) -> Bool {
            state.loadFailed || state.liveEpisodes != nil
        }
        if let activeSeasonID {
            return seasonStates[activeSeasonID].map(settled) ?? false
        }
        return seasonStates.values.contains(where: settled)
    }

    private func releaseDeferredExtrasIfReady() {
        guard extrasDeferred, let context = pendingExtrasContext else { return }
        extrasDeferred = false
        guard sourceGeneration == context.sourceGeneration else {
            pendingExtrasContext = nil
            return
        }
        deferredExtrasTask?.cancel()
        deferredExtrasTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.loadExtras(
                for: context.item,
                children: context.children,
                provider: context.provider,
                sourceGeneration: context.sourceGeneration
            )
            if !Task.isCancelled, self.pendingExtrasContext?.sourceGeneration == context.sourceGeneration {
                self.pendingExtrasContext = nil
            }
        }
    }

    private func cancelDeferredExtras() {
        deferredExtrasTask?.cancel()
        deferredExtrasTask = nil
        pendingExtrasContext = nil
        if extrasDeferred { extrasDeferred = false }
    }

    func waitForDeferredExtras() async {
        await deferredExtrasTask?.value
    }

    /// Cancels ALL off-critical-path enrichment (trailers, ratings, cross-server
    /// discovery, alternate-source fetches) for this page. Called from the detail
    /// view's `onDisappear` — when the user navigates away the work must stop so
    /// it cannot keep occupying the cooperative thread pool and starve the NEXT
    /// page's `provider.item` (the multi-second blank-detail hang).
    public func suspendEnrichment() {
        enrichmentSuspendedDuringLoad = true
        enrichmentTask?.cancel(); enrichmentTask = nil
        // The early metadata/cast fetch and the opening-season prefetch are page-local
        // work. Leaving them running meant a page the viewer had already left kept a
        // network round trip and its decodes alive while Home scrolled — measured as
        // hitching on exit. Both are cancellable, so cancel them here with the rest.
        detailMetadataTask?.cancel(); detailMetadataTask = nil
        episodePrefetchTask?.cancel(); episodePrefetchTask = nil
        streamProbeTask?.cancel(); streamProbeTask = nil
        crossServerDiscoveryTask?.cancel(); crossServerDiscoveryTask = nil
        alternateSourceEnrichmentTask?.cancel(); alternateSourceEnrichmentTask = nil
        serverRatingsTask?.cancel(); serverRatingsTask = nil
        relatedTitlesTask?.cancel(); relatedTitlesTask = nil
        relatedTitlesLoader?.cancel()
        if let deferredExtrasTask {
            deferredExtrasTask.cancel()
            self.deferredExtrasTask = nil
            // Released but not finished: park it again so a return reruns it.
            extrasDeferred = pendingExtrasContext != nil
        }
        seasonLoadingSuspended = true
        seriesSelection.cancelLoadTask()
        cancelSeasonLoads()
        seasonEpisodeRosters.reset()
    }

    /// Resumes enrichment for a page returned to (popped back onto) whose work was
    /// suspended on disappear. No-op during the initial load (which `load()`
    /// drives), for a page still loading, or once enrichment finished — so it
    /// never double-starts or races `load()`.
    public func resumeEnrichmentIfNeeded() {
        if seasonLoadingResumeSourceGeneration == nil {
            seasonLoadingSuspended = false
        }
        if !seasonLoadingSuspended {
            seriesSelection.retriedFailedSeasonKey = nil
            reconcileSeriesSelection()
        }
        if !seasonLoadingSuspended, let id = openingSeasonPrefetchID,
           seasonStates[id]?.episodes == nil, seasonLoads[id] == nil {
            startOpeningSeasonPrefetch(id)
        }
        if relatedTitlesTask == nil, relatedTitlesLoader?.hasResolved == false,
           let relatedTitlesItem {
            loadRelatedTitles(for: relatedTitlesItem)
        }
        if extrasDeferred, deferredExtrasTask == nil, hasSettledActiveSeason() {
            releaseDeferredExtrasIfReady()
        }
        guard hasPaintedFreshDetail else { return }
        if let item = state.value?.item, let activeProvider {
            startStreamProbeEnrichment(
                for: item,
                provider: activeProvider,
                sourceGeneration: sourceGeneration
            )
            if serverRatingsTask == nil, !item.usesProviderRatings,
               let server = activeProvider as? any ServerRatingsProviding {
                startServerRatings(for: item, server: server, generation: sourceGeneration)
            }
        }
        guard !enrichmentComplete, enrichmentTask == nil,
              let item = enrichmentItem else { return }
        startSpeculativeEnrichment(for: item)
    }

    /// Prefer provider-owned files, including cross-server copies. Otherwise show
    /// a server or TMDB YouTube link. Video availability is handled by YouTube.
    private func loadTrailers(
        for item: MediaItem,
        provider: any MediaProvider,
        sourceGeneration: UInt64
    ) async {
        guard !Task.isCancelled, isStillLoaded(item, sourceGeneration: sourceGeneration) else { return }
        let policy = trailerPolicy
        let generation = beginTrailerLoad()
        defer { finishTrailerLoad(generation, sourceGeneration: sourceGeneration) }
        func isCurrent() -> Bool {
            isCurrentTrailerLoad(generation, policy: policy, item: item, sourceGeneration: sourceGeneration)
        }
        guard policy.allowsServerTrailers, isCurrent() else { return }
        let provided = (try? await provider.trailers(for: item.id)) ?? []
        guard isCurrent() else { return }

        let localCount = provided.filter { !$0.isYouTubeTrailer }.count
        let ytCount = provided.count - localCount
        Self.trailerDiag("loadTrailers item=\(item.id) provider=\(provider.kind.rawValue) provided=\(provided.count) local=\(localCount) yt=\(ytCount)")

        // 1) A real local trailer file wins outright — no network verification.
        if let local = provided.first(where: { !$0.isYouTubeTrailer }) {
            guard isStillLoaded(item, sourceGeneration: sourceGeneration) else { return }
            Self.trailerDiag("loadTrailers item=\(item.id) -> LOCAL trailer id=\(local.id)")
            trailers = [tagged(local.markingAsTrailer())]
            return
        }

        // 1b) The active server has no local trailer, but this may be a
        //     cross-server merged title whose OTHER copy (e.g. a Plex twin) does
        //     have a local trailer file. Prefer any server's real local trailer
        //     over the online (YouTube) fallback. The surfaced item is tagged with
        //     the owning server's account so playback routes back to it.
        if let (crossLocal, ownerAccountID) = await firstCrossServerLocalTrailer(
            excluding: activeSourceAccountID,
            sourceGeneration: sourceGeneration,
            isCurrent: isCurrent
        ) {
            guard isCurrent() else { return }
            Self.trailerDiag("loadTrailers item=\(item.id) -> CROSS-SERVER LOCAL trailer id=\(crossLocal.id) account=\(ownerAccountID)")
            trailers = [crossLocal.markingAsTrailer().taggingSource(ownerAccountID)]
            return
        }

        guard isCurrent(), policy.allowsYouTube else { return }
        let serverIDs = orderedUnique(provided.compactMap(\.youTubeTrailerVideoID))

        // 2) A cached decision applies instantly — the main reason a revisited page
        //    no longer repeats the metadata lookup.
        if let cached = trailerCache.outcome(for: item.id) {
            guard isStillLoaded(item, sourceGeneration: sourceGeneration) else { return }
            switch cached {
            case .working(let id): surfaceTrailer(videoID: id, for: item)
            case .none: trailers = []
            }
            return
        }

        // 3) Optimistically show the button from the server's first trailer id
        //    while verification runs, so it isn't gated on the network.
        if let optimistic = serverIDs.first {
            guard isStillLoaded(item, sourceGeneration: sourceGeneration) else { return }
            surfaceTrailer(videoID: optimistic, for: item)
        }

        if serverIDs.isEmpty, Self.trailerMetadataDwellNanos > 0 {
            try? await Task.sleep(nanoseconds: Self.trailerMetadataDwellNanos)
            guard isCurrent() else { return }
        }

        // Validate link syntax only. Do not scrape, probe, or extract YouTube media.
        var workingID = await playableVideoIDResolver(serverIDs)
        guard isCurrent() else { return }
        if workingID == nil {
            let searchIDs = orderedUnique(await onlineTrailerResolver(item).compactMap(\.youTubeTrailerVideoID))
            guard isCurrent() else { return }
            let fresh = searchIDs.filter { !serverIDs.contains($0) }
            if !fresh.isEmpty {
                workingID = await playableVideoIDResolver(fresh)
            }
        }

        guard isCurrent() else { return }
        if let workingID {
            surfaceTrailer(videoID: workingID, for: item)
            trailerCache.record(.working(workingID), for: item.id)
        } else {
            // Neither the server nor metadata supplied a usable link.
            trailers = []
            trailerCache.record(.none, for: item.id)
        }
    }

    /// Whether the loaded detail is still this `item` (guards against a stale
    /// trailer resolution landing after the user navigated away / reloaded).
    private func isStillLoaded(_ item: MediaItem, sourceGeneration: UInt64) -> Bool {
        if self.sourceGeneration == sourceGeneration,
           case let .loaded(detail) = state,
           detail.item.id == item.id {
            return true
        }
        return false
    }

    /// Searches this title's OTHER cross-server copies for a real local trailer
    /// file, returning the first one found with the account id that owns it (so
    /// the caller can tag it for correct playback routing). `nil` when no alternate
    /// source has a local trailer.
    ///
    /// This is what lets a title whose active server (e.g. a Jellyfin twin) only
    /// exposes an online YouTube trailer still play the real local trailer sitting
    /// on another server (e.g. its Plex twin) instead of the online fallback.
    /// Alternate sources come from the merged card (`initialSources`) and any
    /// cross-server discovery already completed (`sources`), deduped by account and
    /// skipping the active source (already checked by the caller).
    private func firstCrossServerLocalTrailer(   // l10n:content — trailer search term
        excluding activeAccountID: String?,
        sourceGeneration: UInt64,
        isCurrent: () -> Bool
    ) async -> (MediaItem, String)? {
        var seenAccounts = Set<String>()
        if let activeAccountID { seenAccounts.insert(activeAccountID) }

        let candidates = initialSources + sources
        Self.trailerDiag("firstCrossServerLocalTrailer candidates=\(candidates.count) initial=\(initialSources.count) enriched=\(sources.count) activeAccount=\(activeAccountID ?? "nil")")
        for source in candidates {
            guard self.sourceGeneration == sourceGeneration, isCurrent() else { return nil }
            guard !seenAccounts.contains(source.accountID) else { continue }
            seenAccounts.insert(source.accountID)
            guard let altProvider = alternateProviderResolver(source.accountID) else { continue }
            let altTrailers = (try? await altProvider.trailers(for: source.itemID)) ?? []
            if let local = altTrailers.first(where: { !$0.isYouTubeTrailer }) {
                return (local, source.accountID)
            }
        }
        return nil
    }

    /// Builds an external YouTube trailer action with the title's presentation context.
    private func surfaceTrailer(videoID: String, for item: MediaItem) {
        trailers = [externalTrailer(videoID: videoID, for: item)]
    }

    private func externalTrailer(videoID: String, for item: MediaItem) -> MediaItem {
        let trailer = MediaItem.youTubeTrailer(
            videoID: videoID,
            title: "\(item.title) — Trailer",
            parentTitle: item.title,
            posterURL: item.posterURL
        )
        return stampTrailerContext(trailer, from: item)
    }

    /// De-duplicates `ids` preserving first-seen order and dropping empties.
    private func orderedUnique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for id in ids where !id.isEmpty && !seen.contains(id) {
            seen.insert(id)
            out.append(id)
        }
        return out
    }

    /// Keep external trailer metadata attached to the parent title. Local trailers
    /// and already-populated fields remain untouched.
    private func stampTrailerContext(_ trailer: MediaItem, from item: MediaItem) -> MediaItem {
        guard trailer.isYouTubeTrailer else { return trailer }
        var copy = trailer
        if copy.parentTitle?.isEmpty != false { copy.parentTitle = item.title }
        if copy.productionYear == nil { copy.productionYear = item.productionYear }
        return copy
    }

    /// Applies a watched-state or progress mutation to the loaded detail, its
    /// children and any loaded season episodes **in place** — updating only the
    /// fields the mutation carries (watched badge, resume position, progress). The
    /// arrays keep their identity and order (no refetch, no momentary emptying), so
    /// SwiftUI updates just the affected cards and the user's focus stays exactly
    /// where it was.
    public func applyWatchedState(_ mutation: MediaItemMutation) {
        guard let mutation = mutation.allowed(by: activeProvider?.trackerWatchHistory) else { return }
        var matchingItem = state.value?.item
        if !sources.isEmpty { matchingItem?.sources = sources }
        let targetsDetail = matchingItem.map(mutation.targets) == true
        let changesWatchState = mutation.played != nil || mutation.resumePosition != nil
            || mutation.playedPercentage != nil || mutation.cascadesToSeasonEpisodes
        let pageItemID = state.value?.item.id
        // Some actions post bare ids (Remove from Continue Watching), so on a series
        // page an episode change with no item to rule it out counts too.
        let mayBelongToSeries = state.value?.item.kind == .series && mutation.item == nil
            && (mutation.kind == nil || mutation.kind == .episode || mutation.kind == .season)
        if changesWatchState, targetsDetail || mayBelongToSeries
            || (pageItemID != nil && mutation.item?.seriesID == pageItemID)
            || state.value?.serverResumeEpisode.map(mutation.targets) == true
            || state.value?.children.contains(where: mutation.targets) == true
            || seasonStates.values.contains(where: { $0.episodes?.contains(where: mutation.targets) == true }) {
            watchChangeCount &+= 1
            seriesSelection.pendingSwitchTargetSE = nil
        }
        if targetsDetail,
           mutation.played != nil || mutation.favorite != nil
            || mutation.resumePosition != nil || mutation.playedPercentage != nil {
            detailWatchMutations.append((mutation, Date()))
        }
        if let item = matchingItem, item.kind == .series,
           mutation.targets(item), mutation.played != nil {
            seasonWatchMutations.removeAll()
        } else if mutation.cascadesToSeasonEpisodes || seasonWatchMutations.contains(where: \.cascadesToSeasonEpisodes)
                    || targetsLoadedEpisodeWatchState(mutation) {
            seasonWatchMutations.append(mutation)
        }
        var seriesPlayedCascade: Bool?
        if case var .loaded(detail) = state {
            // The provider detail has only its own identity; the picker knows
            // the other physical copies. Match through that same source set.
            if !sources.isEmpty { detail.item.sources = sources }
            if detail.item.kind == .series, mutation.targets(detail.item) {
                seriesPlayedCascade = mutation.played
            }
            detail.item = applyingDetailWatchMutations(to: mutation.applied(to: detail.item))
            sources = sources.map { applyingDetailWatchMutations(to: $0) }
            initialSources = initialSources.map { applyingDetailWatchMutations(to: $0) }
            detail.serverResumeEpisode = detail.serverResumeEpisode.map { mutation.applied(to: $0) }
            detail.children = detail.children.map { child in
                var updated = mutation.applied(to: child)
                if let seriesPlayedCascade {
                    updated.isPlayed = seriesPlayedCascade
                    if updated.kind == .season {
                        updated.unwatchedEpisodeCount = seriesPlayedCascade ? 0 : nil
                    }
                }
                return updated
            }
            publish(detail)
        }
        for state in seasonStates.values {
            guard let episodes = state.episodes else { continue }
            state.setEpisodes(episodes.map { episode in
                var updated = mutation.applied(to: episode)
                if let seriesPlayedCascade {
                    updated.isPlayed = seriesPlayedCascade
                }
                return updated
            })
        }
        if case let .loaded(items) = resolvedTrailers {
            resolvedTrailers = .loaded(items.map { mutation.applied(to: $0) })
        }
        if case let .loaded(extras) = resolvedExtrasState {
            extrasState = .loaded(extras.map { extra in
                var copy = extra
                copy.item = mutation.applied(to: extra.item)
                return copy
            })
        }
        if targetsDetail {
            applyUnifiedWatchState()
            persistSnapshot()
        }
        reconcileSeriesSelection()
    }

    private func targetsLoadedEpisodeWatchState(_ mutation: MediaItemMutation) -> Bool {
        guard let detail = state.value, detail.item.kind == .series,
              mutation.played != nil || mutation.resumePosition != nil || mutation.playedPercentage != nil else {
            return false
        }
        return detail.serverResumeEpisode.map(mutation.targets) == true
            || detail.children.contains { $0.kind == .episode && mutation.targets($0) }
            || seasonStates.values.contains { $0.episodes?.contains(where: mutation.targets) == true }
    }

    private func applyingDetailWatchMutations(to source: MediaSourceRef) -> MediaSourceRef {
        detailWatchMutations.reduce(source) { current, change in
            guard change.mutation.matches(accountID: current.accountID, itemID: current.itemID) else { return current }
            var updated = change.mutation.applied(to: current)
            if change.mutation.played != nil || change.mutation.resumePosition != nil {
                updated.lastPlayedAt = change.date
            }
            return updated
        }
    }

    private func applyingDetailWatchMutations(to item: MediaItem) -> MediaItem {
        var updated = detailWatchMutations.reduce(item) { current, change in
            guard change.mutation.targets(current) else { return current }
            var updated = change.mutation.applied(to: current)
            if change.mutation.played != nil || change.mutation.resumePosition != nil {
                updated.lastPlayedAt = change.date
            }
            return updated
        }
        updated.sources = updated.sources.map { applyingDetailWatchMutations(to: $0) }
        return activeProvider?.projectingWatchHistory(updated) ?? updated
    }

    /// Quietly re-fetches the detail, its children, and any season episode lists
    /// already shown, **without** dropping to a full-screen loading state. Used
    /// after a context-menu action (e.g. mark watched) so the hero, child rail
    /// and watched badges reflect the new server state in place.
    public func reload() async {
        guard !isDiscoveryItem else { return }
        guard case .loaded = state else { await load(); return }
        // Capture the active source identity for this reload. An in-place
        // ``switchToSource(accountID:)`` can re-point active* (and start its own
        // reload) while this one is still awaiting the network; re-checking the
        // identity before publishing makes a superseded reload bail instead of
        // painting the previous server's detail/children over the newer one.
        guard let provider = activeProvider else { await load(); return }
        let itemID = activeItemID
        let account = activeSourceAccountID
        let reloadSourceGeneration = sourceGeneration
        func isCurrent() -> Bool {
            isCurrentSource(
                generation: reloadSourceGeneration,
                itemID: itemID,
                accountID: account
            )
        }
        guard let redirected = try? await fetchAndRedirectItem(id: itemID, using: provider) else { return }
        guard !Task.isCancelled, isCurrent() else { return }
        if let seasonID = redirected.preselectedSeasonID {
            preselectedSeasonID = seasonID
        }
        let item = Self.preservingConfirmedStreamFacts(
            in: redirected.item,
            from: state.value?.item
        )
        captureSeriesContext(from: item)
        nativeDetailItem = tagged(item)
        if !artworkSourceIsReady {
            let fresh = tagged(item)
            if var detail = state.value, detail.item.id == fresh.id,
               detail.item.sourceAccountID == fresh.sourceAccountID {
                detail.item = fresh
                state = .loaded(detail)
            } else {
                state = .loaded(Detail(item: fresh, children: []))
            }
            artworkSourceIsReady = true
        }
        if item.kind == .collection {
            if case var .loaded(detail) = state {
                detail.item = tagged(item)
                publish(detail)
            }
            await retryCollectionMembers()
            return
        }
        let listing: EpisodeChildListing?
        switch item.kind {
        case .series, .season, .folder, .collection:
            listing = await fetchChildren(provider, of: item.id)
        default:
            listing = EpisodeChildListing(items: [], evidence: .unknown)
        }
        guard !Task.isCancelled, isCurrent() else { return }
        let children = listing?.items ?? []
        listEvidence.children = listing?.evidence ?? .unknown
        let upcomingSchedule = state.value?.upcomingSchedule
        publish(Detail(
            item: tagged(item),
            children: children.map(tagged),
            childrenLoaded: true,
            childrenLoadFailed: listing == nil,
            upcomingSchedule: upcomingSchedule,
            serverResumeEpisode: serverResumeEpisode
        ))
        sources = sources.map { stampedPrimarySource($0, from: tagged(item)) }
        applyUnifiedWatchState()
        loadUpcomingSchedule(for: item)
        startStreamProbeEnrichment(
            for: item,
            provider: provider,
            sourceGeneration: reloadSourceGeneration
        )
        // Refresh the episode lists that were already loaded for visible seasons.
        var loadedSeasonIDs = Array(seasonEpisodes.keys)
        loadedSeasonIDs.append(contentsOf: seasonLoads.keys.filter { !loadedSeasonIDs.contains($0) })
        cancelSeasonLoads(retryWaiters: true)
        clearSeasonEpisodes()
        listEvidence.seasons.removeAll()
        if seasonLoadingResumeSourceGeneration == reloadSourceGeneration {
            seasonLoadingSuspended = false
            seasonLoadingResumeSourceGeneration = nil
            reconcileSeriesSelection()
        }
        for seasonID in loadedSeasonIDs {
            guard !Task.isCancelled, isCurrent() else { return }
            await loadEpisodes(for: seasonID)
            guard !Task.isCancelled, isCurrent() else { return }
        }
        guard !Task.isCancelled else { return }
        await enrichRatings(for: item, provider: provider, sourceGeneration: reloadSourceGeneration)
        await enrichDetailMetadata(for: item, sourceGeneration: reloadSourceGeneration)
        let defersExtras = deferExtrasUntilActiveSeasonSettles(
            for: item, children: children, provider: provider, sourceGeneration: reloadSourceGeneration
        )
        async let trailers: Void = loadTrailers(
            for: item,
            provider: provider,
            sourceGeneration: reloadSourceGeneration
        )
        async let extras: Void = {
            guard !defersExtras else { return }
            await loadExtras(
                for: item,
                children: children,
                provider: provider,
                sourceGeneration: reloadSourceGeneration
            )
        }()
        _ = await trailers
        _ = await extras
    }

    /// Refreshes resume context without restarting unrelated metadata enrichment.
    public func refreshSeriesContextAfterReturn() async {
        guard state.value?.item.kind == .series else { return }
        await refreshAfterReturn()
    }

    /// Refreshes only the loaded leaf item's watch state. Used on an episode
    /// page after a return: the page must not rebuild children, change seasons,
    /// or navigate. The parent series page refreshes when it is revealed again.
    public func refreshWatchStateOnly() async {
        switch state.value?.item.kind {
        case .episode, .movie, .video:
            await refreshAfterReturn()
        default:
            return
        }
    }

    private func refreshAfterReturn() async {
        guard !isDiscoveryItem, !Task.isCancelled,
              case let .loaded(detail) = state, detail.childrenLoaded,
              let provider = activeProvider else { return }
        // Return-path telemetry (PLZXFAN-gated; counts and kinds only). The detail
        // half of the reported reflow has never been measurable, and the suspects are
        // exactly here: this force-refreshes every season, which drives the inline
        // rail's `displayedEpisodes == nil` skeleton gate.
        let diagnosticsOn = FanoutDiagnostics.isEnabled
        if diagnosticsOn {
            FanoutDiagnostics.emit(
                "DETAILRETURN begin kind=\(detail.item.kind.rawValue) "
                + "children=\(detail.children.count) seasons=\(seasonEpisodes.count) "
                + "childrenLoaded=\(!detail.children.isEmpty)"
            )
        }
        defer {
            if diagnosticsOn {
                FanoutDiagnostics.emit(
                    "DETAILRETURN end kind=\(detail.item.kind.rawValue) "
                    + "seasons=\(seasonEpisodes.count) "
                    + "episodeCounts=\(seasonEpisodes.values.map(\.count).sorted())"
                )
            }
        }
        let generation = sourceGeneration
        let itemID = activeItemID
        let accountID = activeSourceAccountID
        let refreshWatchChangeCount = watchChangeCount
        returnRefreshGeneration &+= 1
        let refreshGeneration = returnRefreshGeneration
        let isSeries = detail.item.kind == .series
        func isCurrent() -> Bool {
            !Task.isCancelled && returnRefreshGeneration == refreshGeneration
                && isCurrentSource(generation: generation, itemID: itemID, accountID: accountID)
        }
        if isSeries { resumeResolution.isResolving = true }
        defer {
            if sourceGeneration == generation, returnRefreshGeneration == refreshGeneration, isSeries {
                resumeResolution.isResolving = false
                reconcileSeriesSelection()
            }
        }
        do {
            // A season route can display its parent series while activeItemID
            // still identifies the originally requested season.
            let fetched = try await provider.item(id: detail.item.id)
            guard isCurrent() else { return }
            guard fetched.id == detail.item.id, fetched.kind == detail.item.kind,
                  fetched.sourceAccountID == nil || fetched.sourceAccountID == accountID else {
                throw AppError.invalidResponse
            }
            var children = detail.children
            var evidence = listEvidence.children
            var resume = detail.serverResumeEpisode
            if isSeries {
                async let freshChildren = EpisodeChildListing.fetch(from: provider, containerID: detail.item.id)
                async let freshResume = requestServerResumeEpisode(for: fetched, provider: provider)
                let (listing, freshEpisode) = try await (freshChildren, freshResume)
                children = listing.items
                evidence = listing.evidence
                resume = freshEpisode
            }
            guard isCurrent(), case var .loaded(current) = state else { return }
            current.item = tagged(Self.applyingWatchState(from: fetched, to: current.item))
            if isSeries {
                listEvidence.children = evidence
                current.children = children.map(tagged)
                current.childrenLoaded = true
                current.childrenLoadFailed = false
                current.serverResumeEpisode = resume.map(tagged)
                resumeResolution.isResolving = false
                seriesSelection.pendingSwitchTargetSE = nil
            }
            publish(current)
            if isSeries {
                reconcileSeriesSelection()
            }
            refreshedWatchChangeCount = max(refreshedWatchChangeCount, refreshWatchChangeCount)
            sources = sources.map { source in
                guard source.accountID == accountID, source.itemID == fetched.id else { return source }
                var copy = source
                copy.resumePosition = fetched.resumePosition
                copy.playedPercentage = fetched.playedPercentage
                copy.unwatchedEpisodeCount = fetched.unwatchedEpisodeCount
                copy.isPlayed = fetched.isPlayed
                copy.hasBeenPlayed = fetched.hasBeenPlayed
                copy.lastPlayedAt = fetched.lastPlayedAt
                return copy
            }
            applyUnifiedWatchState()
            persistSnapshot()
            if isSeries {
                let seasonIDs = Array(seasonEpisodes.keys)
                for seasonID in seasonIDs where children.contains(where: { $0.id == seasonID }) {
                    guard isCurrent() else { return }
                    await loadEpisodes(for: seasonID, forceRefresh: true)
                }
            }
        } catch {
            guard isCurrent(), !(error is CancellationError), (error as? AppError) != .cancelled else { return }
            // Provider errors can contain credentialed URLs; log only the type.
            PlozzLog.networking.error("Detail return refresh failed (\(String(reflecting: type(of: error))))")
        }
    }

    private static func applyingWatchState(from source: MediaItem, to target: MediaItem) -> MediaItem {
        var copy = target
        copy.resumePosition = source.resumePosition
        copy.playedPercentage = source.playedPercentage
        copy.unwatchedEpisodeCount = source.unwatchedEpisodeCount
        copy.isPlayed = source.isPlayed
        copy.hasBeenPlayed = source.hasBeenPlayed
        copy.lastPlayedAt = source.lastPlayedAt
        return copy
    }

    /// Whether the page can switch to `accountID`'s copy of this title in place —
    /// i.e. that server is one of the known cross-server `sources`, an alternate
    /// provider resolves for it, and it isn't already the active server.
    public func canSwitchToSource(accountID: String) -> Bool {
        guard accountID != activeSourceAccountID,
              sources.contains(where: { $0.accountID == accountID }),
              alternateProviderResolver(accountID) != nil else { return false }
        return true
    }

    /// When a title is opened from a Plex watchlist / Discover row it loads with a
    /// global Discover id as `activeItemID`, but the identity index has already
    /// resolved the real library copy (with its server ratingKey) into
    /// `initialSources`. Adopt that library id for the active account up front so
    /// `item(id:)` / `children(of:)` run against the real library item. No-op on
    /// the normal library/Home path, where `activeItemID` already matches a known
    /// library source for the active account.
    private func adoptLibraryItemIDForActiveAccountIfNeeded() {
        guard let account = activeSourceAccountID,
              !initialSources.contains(where: {
                  $0.accountID == account && $0.itemID == activeItemID
              }),
              let librarySource = initialSources.first(where: {
                  $0.accountID == account
              })
        else { return }
        activeItemID = librarySource.itemID
    }

    /// Switches the page to another server's copy of this title IN PLACE — without
    /// pushing a navigation entry — and reloads that server's children/episodes.
    ///
    /// This brings a **series** server-switch to parity with how movies already
    /// switch source via a state override: the cross-server picker still shows
    /// every server, episode preservation (same S·E) and origin-aware version
    /// defaulting still work, but pressing Back returns to the origin rather than
    /// walking back through each previously-selected server. The per-server item
    /// ids differ, so `activeProvider`/`activeItemID`/`activeSourceAccountID` are
    /// re-pointed (re-keying snapshot + episode caches) and the children reload
    /// from the new server; `sources` itself is left intact so the picker keeps
    /// every server. No-op for an unknown/already-active account.
    public func switchToSource(accountID: String) async {
        guard accountID != activeSourceAccountID,
              let source = sources.first(where: { $0.accountID == accountID }),
              let provider = alternateProviderResolver(accountID) else { return }

        openingResolver = nil
        // Stop the old server's speculative enrichment so it can't clobber the new
        // server's source list after the switch.
        suspendEnrichment()

        if seriesSelection.isConfigured {
            let sourceEpisode = seriesSelection.playTarget ?? (
                seriesSelection.boundSourceGeneration == seriesSelection.initialSourceGeneration
                    ? seriesSelection.initialEpisode
                    : nil
            )
            if let season = sourceEpisode?.seasonNumber,
               let episode = sourceEpisode?.episodeNumber {
                seriesSelection.pendingSwitchTargetSE = (season, episode)
            } else {
                seriesSelection.pendingSwitchTargetSE = nil
            }
        }

        invalidateSourceOperations()
        activeProvider = provider
        activeItemID = source.itemID
        activeSourceAccountID = accountID
        nativeDetailItem = nil
        artworkSourceIsReady = false
        interruptedLanguageSeasonIDs = []
        resolvedTrailers = .loading
        extrasState = .idle
        seasonLoadingResumeSourceGeneration = sourceGeneration

        // Drop the old server's per-season episode caches so the rail reloads from
        // the new server (its ids differ); the season list reloads via reload().
        clearSeasonEpisodes()
        seasonWatchMutations = []
        activeSeasonID = nil
        preselectedSeasonID = nil

        // Reload the new server's detail + children in place over the existing
        // hero (no spinner). reload() now reads activeProvider/activeItemID.
        let generation = sourceGeneration
        let previousLookup = trailerLoadGeneration
        await reload()
        // A failed source fetch can leave the old hero visible without ever starting a lookup.
        if sourceGeneration == generation, trailerLoadGeneration == previousLookup {
            resolvedTrailers = .idle
        }
    }

    /// Fetches a container's children (seasons/episodes) but never waits forever:
    /// a server that is up but degraded (e.g. a Jellyfin returning no libraries, or
    /// a stale cross-server id) can leave `children(of:)` hanging, which is what
    /// stranded the episode browser on "loading… forever". If the fetch doesn't
    /// finish within `timeout`, it's cancelled. Failure is not a successful empty listing.
    private func fetchChildren(
        _ provider: any MediaProvider,
        of itemID: String,
        timeout: Duration = .seconds(20)
    ) async -> EpisodeChildListing? {
        await withTaskGroup(of: EpisodeChildListing?.self) { group in
            group.addTask { try? await EpisodeChildListing.fetch(from: provider, containerID: itemID) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            for await result in group {
                // First task to finish wins: the children fetch (even an empty
                // list) → use it; the timeout or a failed fetch → no listing.
                return result
            }
            return nil
        }
    }

    /// Reads bounded pages without changing the existing collection detail/rail
    /// presentation. A failed later page is never cached as an empty collection.
    public func retryCollectionMembers() async {
        guard case var .loaded(detail) = state, detail.item.kind == .collection,
              let provider = activeProvider else { return }
        collectionLoadGeneration &+= 1
        let requestGeneration = collectionLoadGeneration
        let generation = sourceGeneration
        let itemID = detail.item.id
        detail.collectionMembersState = .loading
        publish(detail)

        do {
            var members: [MediaItem] = []
            var seen = Set<String>()
            var start = 0
            while true {
                try Task.checkCancellation()
                let page = try await provider.collectionMembers(
                    of: itemID, page: PageRequest(startIndex: start)
                )
                guard !Task.isCancelled,
                      requestGeneration == collectionLoadGeneration,
                      isStillLoaded(detail.item, sourceGeneration: generation) else { return }
                guard page.startIndex == start, page.totalCount >= 0 else {
                    throw AppError.invalidResponse
                }
                if page.items.isEmpty {
                    guard start >= page.totalCount else { throw AppError.invalidResponse }
                    break
                }
                let additions = page.items.filter { seen.insert($0.id).inserted }
                guard !additions.isEmpty else { throw AppError.invalidResponse }
                members.append(contentsOf: additions)
                start += page.items.count
                if start >= page.totalCount { break }
            }
            guard !Task.isCancelled,
                  requestGeneration == collectionLoadGeneration,
                  isStillLoaded(detail.item, sourceGeneration: generation),
                  case var .loaded(current) = state else { return }
            current.children = members.map(tagged)
            current.childrenLoaded = true
            current.collectionMembersState = members.isEmpty ? .empty : .loaded(members.count)
            publish(current)
            persistSnapshot()
        } catch {
            guard !Task.isCancelled,
                  !(error is CancellationError),
                  (error as? AppError) != .cancelled,
                  requestGeneration == collectionLoadGeneration,
                  isStillLoaded(detail.item, sourceGeneration: generation),
                  case var .loaded(current) = state else { return }
            current.collectionMembersState = .failed((error as? AppError) ?? .unknown(""))
            publish(current)
        }
    }

    /// Library availability changed on a retained detail page.
    public func refreshRelatedLibraryScope() {
        guard let relatedTitlesItem else { return }
        relatedTitlesTask?.cancel()
        relatedTitlesTask = nil
        relatedTitlesLoader?.cancel()
        loadRelatedTitles(for: relatedTitlesItem)
    }

    /// Resolves the Related row, when a loader was supplied.
    ///
    /// Never delays detail content. Owned separately so leaving the page also
    /// cancels indexed lookups and fallback searches.
    private func loadRelatedTitles(for item: MediaItem) {
        guard let relatedTitlesLoader else { return }
        // Enrichment rewrites the item (ratings, overview, credits) and then calls
        // this again. Restarting the fetch for the same subject cancelled the
        // in-flight request and started a second one, so the row's arrival time
        // depended on which pass finished last — the reported "related loads slower
        // depending, inconsistent". Same subject while a fetch is running or done is
        // a no-op; only a different item restarts it.
        if relatedTitlesItem?.id == item.id,
           relatedTitlesTask != nil || relatedTitlesLoader.hasResolved {
            return
        }
        if relatedTitlesTask != nil {
            relatedTitlesTask?.cancel()
            relatedTitlesLoader.cancel()
        }
        relatedTitlesItem = item
        let mode = DetailOpenEnvironment.relatedTitlesDisplayMode(isDiscoveryItem: isDiscoveryItem)
        relatedTitlesTask = Task { [weak self] in
            await relatedTitlesLoader.load(for: item, displayMode: mode)
            guard !Task.isCancelled else { return }
            self?.relatedTitlesTask = nil
        }
    }

    /// Fills ``upcomingSchedule`` from cache, then refreshes it in the background.
    ///
    /// Series only — a movie has no schedule — and never awaited by the caller, so
    /// neither the cache read nor the network refresh can delay the detail page.
    private func loadUpcomingSchedule(for item: MediaItem) {
        guard item.kind == .series else { return }
        // Series-scoped so a share copy and a server copy of the same show resolve
        // to one cache entry once ids land, instead of each holding its own.
        let query = MetadataQuery(item).seriesScoped
        Task { [weak self] in
            guard let self else { return }
            if let cached = await SeriesScheduleResolver.shared.cachedRecord(for: query) {
                await MainActor.run { self.applyUpcomingSchedule(cached) }
            }
            // Refresh regardless: a fresh record short-circuits inside the resolver
            // with no network, and a stale one advances to the next episode once the
            // current one airs.
            // `foregroundFill`: the user is looking at this series right now, so it
            // goes ahead of the passive backlog.
            let refreshed = await SeriesScheduleResolver.shared.refresh(query, tier: .foregroundFill)
            await MainActor.run { self.applyUpcomingSchedule(refreshed) }
        }
    }

    /// Republishes `state` with the schedule attached, leaving everything else as-is.
    private func applyUpcomingSchedule(_ record: SeriesScheduleRecord) {
        guard var detail = state.value, detail.upcomingSchedule != record else { return }
        detail.upcomingSchedule = record
        publish(detail)
        persistSnapshot()
    }

    /// Returns whether the server answered; a failed lookup still publishes no resume.
    private func publishServerResumeEpisode(
        for item: MediaItem,
        provider: any MediaProvider,
        sourceGeneration: UInt64
    ) async -> Bool {
        guard item.kind == .series else { return true }
        let (resume, answered) = await fetchServerResumeEpisode(for: item, provider: provider)
        guard !Task.isCancelled,
              isStillLoaded(item, sourceGeneration: sourceGeneration),
              var detail = state.value else { return false }
        detail.serverResumeEpisode = resume.map(tagged)
        resumeResolution.isResolving = false
        publish(detail)
        reconcileSeriesSelection()
        return answered
    }

    private func fetchServerResumeEpisode(
        for item: MediaItem,
        provider: any MediaProvider
    ) async -> (episode: MediaItem?, answered: Bool) {
        guard item.kind == .series else { return (nil, true) }
        do {
            return (try await requestServerResumeEpisode(for: item, provider: provider), true)
        } catch is CancellationError {
            return (nil, false)
        } catch let error as AppError where error == .cancelled {
            return (nil, false)
        } catch {
            PlozzLog.networking.error("Series resume lookup failed (\(String(reflecting: type(of: error))))")
            return (nil, false)
        }
    }

    private func requestServerResumeEpisode(
        for item: MediaItem, provider: any MediaProvider
    ) async throws -> MediaItem? {
        let accountID = item.sourceAccountID ?? activeSourceAccountID
        let history = provider.trackerWatchHistory
        let historyRevision = history?.revision
        let episode: MediaItem?
        if history?.enabled == true {
            episode = try await TrackerHistoryFeed(provider: provider, accountID: accountID).seriesEntry(for: item)
        } else if let scopedProvider = provider as? any SeriesResumeProviding {
            episode = try await scopedProvider.resumeEpisode(inSeries: item.id)
        } else {
            // A preview-sized feed can miss a series farther down Continue Watching.
            let feed = try await provider.homeContinueWatching(limit: .max, inLibraries: nil, separateNextUp: false)
            episode = feed.first { $0.seriesID == item.id }
        }
        guard history?.revision == historyRevision else { throw CancellationError() }
        guard let episode else { return nil }
        guard episode.kind == .episode, episode.seriesID == item.id,
              episode.sourceAccountID == nil || episode.sourceAccountID == accountID else {
            throw AppError.invalidResponse
        }
        return episode
    }

    /// Speculative artwork waits outside the image limiter for the currently
    /// selected list. Explicit selection and preloading share the same in-flight
    /// fetch; a failed selected season is not retried by an artwork warmer.
    public func prepareForSpeculativeSeasonArtwork(
        selectedSeasonID: @MainActor () -> String?
    ) async -> Bool {
        while !Task.isCancelled {
            guard let id = selectedSeasonID() else { return false }
            switch seasonLoadState(for: id) {
            case .loaded:
                return true
            case .failed:
                return false
            case .notLoaded:
                await loadEpisodes(for: id)
            }
            guard !Task.isCancelled else { return false }
            if selectedSeasonID() != id { continue }
            return seasonLoadState(for: id).authoritativeEpisodes != nil
        }
        return false
    }

    /// Loads episode children from a season or the active series container.
    /// Concurrent calls coalesce onto one request and all await its result. Fetch
    /// failures cache an empty list so a missing season does not retry on every
    /// focus change.
    public func loadEpisodes(for seasonID: String, forceRefresh: Bool = false, rememberSeason: Bool = true) async {
        guard let provider = activeProvider else { return }
        if rememberSeason { lastLoadedSeasonID = seasonID }
        let sourceItemID = activeItemID
        let sourceAccountID = activeSourceAccountID
        let loadSourceGeneration = sourceGeneration
        var needsForcedRefresh = forceRefresh
        while !Task.isCancelled,
              !seasonLoadingSuspended,
              sourceGeneration == loadSourceGeneration,
              activeItemID == sourceItemID,
              activeSourceAccountID == sourceAccountID {
            guard isCurrentEpisodeContainerID(seasonID) else { return }
            var load: SeasonLoad
            if let existing = seasonLoads[seasonID], !needsForcedRefresh {
                load = existing
            } else {
                // A season whose fetch failed holds a placeholder `[]`, not an
                // answer, so it stays eligible for another attempt: without this
                // one dropped request would leave the season permanently empty
                // for as long as the page is open. Retries are still bounded —
                // the caller reaches here on discrete events (open, season
                // change, refresh), not on every focus move.
                if !needsForcedRefresh, seasonStates[seasonID]?.liveEpisodes != nil {
                    return
                }
                let token = UUID()
                load = SeasonLoad(token: token)
                let superseded = seasonLoads[seasonID]
                let seriesID = state.value?.item.kind == .series ? state.value?.item.id : nil
                let isSeriesContainer = seasonID == (seriesID ?? activeItemID)
                load.task = Task { @MainActor [weak self, weak load, provider] in
                    defer {
                        if self?.seasonLoads[seasonID]?.token == token {
                            self?.seasonLoads.removeValue(forKey: seasonID)
                        }
                        load?.finish()
                    }
                    // Distinguish "the server says this season is empty" from
                    // "the request failed": both cache `[]` so neither retries on
                    // every focus change, but only the first is an answer.
                    let listing = try? await EpisodeChildListing.fetch(
                        from: provider, containerID: seasonID, seriesID: isSeriesContainer ? nil : seriesID
                    )
                    let episodes = (listing?.items ?? []).filter { !isSeriesContainer || $0.kind == .episode }.map { item in
                        var episode = item
                        if !isSeriesContainer, episode.kind == .episode, episode.seasonID == nil {
                            episode.seasonID = seasonID
                        }
                        return episode
                    }
                    guard !Task.isCancelled,
                          let self,
                          self.seasonLoads[seasonID]?.token == token,
                          self.sourceGeneration == loadSourceGeneration,
                          self.activeItemID == sourceItemID,
                          self.activeSourceAccountID == sourceAccountID else { return }
                    let state = self.seasonState(for: seasonID)
                    defer {
                        if self.activeSeasonID == nil || self.activeSeasonID == seasonID {
                            self.releaseDeferredExtrasIfReady()
                        }
                    }
                    if listing == nil {
                        if state.liveEpisodes == nil {
                            state.setLoadFailed(true)
                            self.listEvidence.seasons[seasonID] = .unknown
                            state.setEpisodes([])
                            state.setFromSnapshot(false)
                        }
                    } else {
                        state.setLoadFailed(false)
                        self.listEvidence.seasons[seasonID] = listing?.evidence ?? .unknown
                        state.setEpisodes(self.stampSeriesTMDb(into: episodes.map(self.tagged)))
                        if provider.kind == .mediaShare, self.seasonOverviewLoader != nil {
                            self.listEvidence.overviews[seasonID] = .init(revision: token)
                        }
                        state.setFromSnapshot(false)
                        self.persistSnapshot()
                    }
                    self.reconcileSeriesSelection()
                }
                seasonLoads[seasonID] = load
                superseded?.supersede(with: load)
            }
            needsForcedRefresh = false
            awaitingLoad: while true {
                switch await load.wait() {
                case .completed:
                    return
                case let .invalidated(generation):
                    guard generation > lastNonRetrySeasonLoadGeneration else { return }
                    break awaitingLoad
                case .callerCancelled:
                    return
                case .superseded(let replacement):
                    load = replacement
                }
            }
        }
    }

    /// Loads the complete canonical episode metadata for one season.
    ///
    /// Ordinary calls for the same season coalesce while a request is running.
    /// `forceRefresh` supersedes an in-flight request so a changed metadata
    /// connection cannot publish its old answer afterward. Successful, empty,
    /// unavailable, and failed answers remain view-scoped terminal states.
    public func loadSeasonEpisodeRoster(
        for seasonNumber: Int,
        forceRefresh: Bool = false
    ) async {
        guard seasonNumber >= 0,
              let loader = seasonEpisodeRosterLoader,
              let item = state.value?.item,
              item.kind == .series,
              let seriesTMDbID = seriesTMDbID(for: item), seriesTMDbID > 0 else {
            seasonEpisodeRosters.markUnavailable(for: seasonNumber)
            return
        }
        guard !seasonLoadingSuspended else { return }
        let requestSourceGeneration = sourceGeneration
        let requestItemID = activeItemID
        let requestDetailItemID = item.id
        let requestAccountID = activeSourceAccountID
        await seasonEpisodeRosters.load(
            item: item, number: seasonNumber, seriesTMDbID: seriesTMDbID,
            forceRefresh: forceRefresh, loader: loader
        ) { [weak self] in
            guard let self,
                  self.isCurrentSource(
                    generation: requestSourceGeneration,
                    itemID: requestItemID,
                    accountID: requestAccountID
                  ),
                  let current = self.state.value?.item,
                  current.id == requestDetailItemID,
                  self.seriesTMDbID(for: current) == seriesTMDbID else { return false }
            return true
        }
    }

    public func seasonOverviewRequest(for seasonID: String?) -> SeasonOverviewRequest? {
        guard !seasonLoadingSuspended, let seasonID, let revision = listEvidence.overviews[seasonID]?.revision,
              let detail = state.value, detail.item.kind == .series, !detail.item.providerIDs.isEmpty,
              let number = detail.children.first(where: { $0.kind == .season && $0.id == seasonID })?.seasonNumber
        else { return nil }
        let series = detail.item
        return .init(seasonID: seasonID, seriesID: series.id, language: metadataLanguage,
                     number: number, providerIDs: series.providerIDs, revision: revision)
    }

    public func fillSeasonOverviews(_ request: SeasonOverviewRequest?) async {
        guard let request, seasonOverviewRequest(for: request.seasonID) == request,
              let series = state.value?.item, let seasonOverviewLoader else { return }
        func missingNumber(_ item: MediaItem) -> Int? {
            switch item.episodeOrdering ?? series.episodeOrdering {
            case .none, .aired, .tmdb, .tvdbDefault: break
            default: return nil
            }
            guard item.kind == .episode, item.seriesID == request.seriesID, item.seasonID == request.seasonID,
                  item.sourceAccountID == activeSourceAccountID, item.seasonNumber == request.number,
                  let n = item.episodeNumber, n > 0, (item.episodeNumberEnd ?? n) == n,
                  item.overview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return nil }
            return n
        }
        let missing = Set((seasonStates[request.seasonID]?.episodes ?? []).compactMap { missingNumber($0) })
        guard !missing.isEmpty, !Task.isCancelled else { return }
        let plots = await seasonOverviewLoader(series, request.number, missing, request.language)
        guard !Task.isCancelled, !plots.isEmpty, seasonOverviewRequest(for: request.seasonID) == request,
              let state = seasonStates[request.seasonID], var current = state.episodes else { return }
        var filledEpisodeIDs: Set<String> = []
        for index in current.indices {
            guard let n = missingNumber(current[index]), let plot = plots[n] else { continue }
            current[index].overview = plot.value
            current[index].metadataProvenance.set(plot, for: .overview)
            filledEpisodeIDs.insert(current[index].id)
        }
        if !filledEpisodeIDs.isEmpty {
            listEvidence.overviews[request.seasonID]?.filledEpisodeIDs.formUnion(filledEpisodeIDs)
            state.setEpisodes(current)
            persistSnapshot()
        }
    }

    /// Patches resolved stills into the latest cache instead of replacing an old
    /// array snapshot, preserving badge/watch-state enrichment that may have
    /// completed while artwork resolution was suspended.
    public func mergeResolvedEpisodePosterURLs(_ posterURLs: [String: URL], for seasonID: String) {
        guard !posterURLs.isEmpty, let state = seasonStates[seasonID], var episodes = state.episodes else { return }
        var changed = false
        for index in episodes.indices {
            guard let posterURL = posterURLs[episodes[index].id],
                  episodes[index].posterURL != posterURL else { continue }
            episodes[index].posterURL = posterURL
            changed = true
        }
        if changed {
            state.setEpisodes(episodes)
        }
    }

    private func cancelSeasonLoads(retryWaiters: Bool = false) {
        let permitsRetry = retryWaiters && !seasonLoadingSuspended
        seasonLoadGeneration += 1
        if !permitsRetry {
            lastNonRetrySeasonLoadGeneration = seasonLoadGeneration
        }
        let invalidated = seasonLoads.values
        seasonLoads.removeAll()
        invalidated.forEach {
            $0.invalidate(generation: seasonLoadGeneration)
            $0.task?.cancel()
        }
    }

    public func episodeBadgeEnrichmentKey(for episode: MediaItem?) -> String? {
        guard let episode, episode.kind == .episode else { return nil }
        return "\(sourceGeneration):\(episode.id)"
    }

    /// Overlay technical facts without replacing current progress, numbering or
    /// ownership. A later sparse season/resume result must not erase hero badges.
    public func episodeWithEnrichedBadges(_ episode: MediaItem) -> MediaItem {
        if hasNoPlaybackStreams(for: episode) {
            var unavailable = episode
            unavailable.versions = []
            return unavailable
        }
        guard episode.kind == .episode,
              episode.sourceAccountID == nil || activeSourceAccountID == nil
                || episode.sourceAccountID == activeSourceAccountID,
              let full = episodeBadgeEnrichment[episode.id] else { return episode }
        var enriched = episode
        enriched.mediaInfo = full.mediaInfo ?? enriched.mediaInfo
        if episodeBadgeEnrichment.hasAuthoritativeInventory(for: episode.id) || !full.versions.isEmpty {
            enriched.versions = full.versions
        }
        if episodeBadgeEnrichment.hasAuthoritativeInventory(for: episode.id) {
            enriched.sources = full.sources
        }
        return enriched
    }

    /// Fetches presentation metadata once per episode/source, without probing,
    /// without rewriting the rail or replacing the series' editorial hero.
    public func enrichEpisodeBadgesIfNeeded(_ episode: MediaItem) async -> MediaItem? {
        guard let activeProvider, episode.kind == .episode,
              episode.sourceAccountID == nil || activeSourceAccountID == nil
                || episode.sourceAccountID == activeSourceAccountID else { return nil }
        if episodeBadgeEnrichment[episode.id] != nil {
            return episodeWithEnrichedBadges(episode)
        }
        let generation = sourceGeneration
        let itemID = activeItemID
        let accountID = activeSourceAccountID
        let provider = activeProvider
        do {
            let full = try await provider.item(id: episode.id)
            guard !Task.isCancelled,
                  isCurrentSource(generation: generation, itemID: itemID, accountID: accountID) else { return nil }
            guard full.id == episode.id, full.kind == .episode,
                  full.sourceAccountID == nil || full.sourceAccountID == accountID else {
                PlaybackPreparationDiagnostics.identityFailure(
                    provider: provider.kind, operation: .episodeVersions, expectedID: episode.id,
                    expectedKind: .episode, expectedAccountID: accountID, resolved: full
                )
                PlozzLog.playback.error("Episode metadata did not match the requested source.")
                return nil
            }
            episodeBadgeEnrichment.store(full)
            HandoffDiagnostics.emit("detail episode metadata versions=\(full.versions.count) badges=\(full.technicalBadges.count)")
            return episodeWithEnrichedBadges(episode)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), (error as? AppError) != .cancelled,
                  isCurrentSource(generation: generation, itemID: itemID, accountID: accountID) else { return nil }
            _ = PlaybackVersionChoiceModel.reportFailure(error, stage: "episode-detail")
            return nil
        }
    }

    /// Stamps an item with this detail's owning account (if any) so navigation
    /// keeps routing to the right provider.
    private func tagged(_ item: MediaItem) -> MediaItem {
        var tagged = activeSourceAccountID.map { item.taggingSource($0) } ?? item
        if item.kind == state.value?.item.kind,
           let url = state.value?.item.metadataProvenance.wetrakrWatchlistURL {
            tagged.metadataProvenance[MetadataField(rawValue: "watchlist.wetrakr")] =
                MetadataAttribution(source: .wetrakr, sourceURL: url)
        }
        tagged.rejectedSourceIDs.formUnion(rejectedSourceIDs)
        tagged.sources.removeAll { tagged.rejectedSourceIDs.contains($0.id) }
        if editionOpeningSource?.matches(tagged) == true {
            tagged.editionOpeningSource = editionOpeningSource
            tagged.edition = Self.nonblank(tagged.edition) ?? Self.nonblank(openingEdition)
        } else {
            tagged.editionOpeningSource = nil
        }
        let updated = seasonWatchMutations.reduce(tagged) { item, mutation in
            mutation.applied(to: item)
        }
        return applyingDetailWatchMutations(to: updated)
    }

    private func isCurrentSource(
        generation: UInt64,
        itemID: String,
        accountID: String?
    ) -> Bool {
        sourceGeneration == generation
            && activeItemID == itemID
            && activeSourceAccountID == accountID
    }

    private func isCurrentEpisodeContainerID(_ containerID: String) -> Bool {
        containerID == activeItemID
            || containerID == state.value?.item.id
            || state.value?.children.contains(where: { $0.id == containerID }) == true
    }

    private func seriesTMDbID(for item: MediaItem) -> Int? {
        item.providerID(.tmdb).flatMap(Int.init)
            ?? item.providerID(.seriesTmdb).flatMap(Int.init)
    }

    private func invalidateSourceOperations(preservingSeriesSelection: Bool = false) {
        listEvidence.overviews.removeAll()
        listEvidence.children = .unknown
        listEvidence.seasons.removeAll()
        presentationReadiness.hasRestoredMetadata = false
        sourceGeneration += 1
        returnRefreshGeneration &+= 1
        resumeResolution.isResolving = false
        serverRatingsTask?.cancel()
        serverRatingsTask = nil
        cancelDeferredExtras()
        if var detail = state.value, detail.serverResumeEpisode != nil {
            detail.serverResumeEpisode = nil
            state = .loaded(detail)
        }
        seasonLoadingResumeSourceGeneration = nil
        snapshotRestoreTask?.cancel()
        snapshotRestoreTask = nil
        pendingSnapshotWrite?.cancel()
        pendingSnapshotWrite = nil
        episodeBadgeEnrichment.reset()
        playbackInventoryState.reset()
        seasonEpisodeRosters.reset()
        if seriesSelection.isConfigured {
            if preservingSeriesSelection {
                seriesSelection.rebindSameSourceGeneration(sourceGeneration)
            } else {
                seriesSelection.resetForSourceGeneration(sourceGeneration)
            }
        } else {
            seriesSelection.cancelLoadTask()
        }
    }

    /// Captures the series-level context (TMDb id + anime ids/genre) used to stamp
    /// episodes as they load. Cleared for non-series details.
    private func captureSeriesContext(from item: MediaItem) {
        guard item.kind == .series else {
            seriesEpisodeContext = nil
            return
        }
        seriesEpisodeContext = SeriesEpisodeContext(series: item)
    }

    /// Paints a restored ``DetailSnapshotCache`` snapshot so a revisited title
    /// shows its hero, season list, schedule, and server picker instantly. Episode
    /// rails deliberately wait for one live fetch from the already-selected server
    /// so a stale cached rail can never be replaced underneath the viewer.
    private func applySnapshot(_ snapshot: DetailSnapshotCache.Snapshot) {
        listEvidence.children = .snapshot
        retainSourceRejections(snapshot.item.rejectedSourceIDs)
        let item = tagged(snapshot.item)
        captureSeriesContext(from: item)
        // A snapshot's children are a COMPLETED fetch persisted from a prior visit,
        // so mark them loaded — otherwise a revisited folder would flash its
        // loading placeholder (and, worse, never distinguish empty-from-loading).
        publish(Detail(
            item: item,
            children: snapshot.children.map(tagged),
            childrenLoaded: true,
            upcomingSchedule: snapshot.upcomingSchedule,
            serverResumeEpisode: serverResumeEpisode
        ))
        // Restore the episodes for the season this page will actually open on — the
        // snapshot already persists them, and ignoring them left the rail empty on
        // every revisit, so a series reopened a second later still painted
        // placeholders and fetched again.
        //
        // Deliberately bounded, because this is a low-RAM path (a 3 GB Apple TV is the
        // smallest supported device): a snapshot can hold episodes for every season
        // the viewer browsed, and mapping all of them into memory to paint one rail is
        // pure waste. Only the opening season is restored, and only its first
        // `maxRestoredEpisodesPerSeason` — the rail is lazy and the live fetch fills
        // the rest on demand. Everything else stays on disk until a page needs it.
        if !snapshot.seasonEpisodes.isEmpty,
           let openingSeasonID = snapshotOpeningSeasonID(in: snapshot.children) {
            restoreSnapshotEpisodes(from: snapshot, for: openingSeasonID)
        }
        if snapshot.sources.count > 1 {
            let restored = prunedToActiveAccounts(snapshot.sources)
            if restored.count > 1 {
                sources = restored
                applyUnifiedWatchState()
            }
        }
    }

    /// Applies a snapshot that lost the race to the live fetch. On a genuinely cold
    /// open (no hero painted yet) it restores the full snapshot; otherwise it keeps
    /// whatever hero is showing and only ADOPTS enrichments the current state still
    /// lacks — so a revisit still gets its season picker, schedule, and server picker
    /// instantly from disk without ever downgrading a fresher render.
    private func startSnapshotRestore() {
        snapshotRestoreTask?.cancel()
        let key = snapshotKey
        let cache = snapshotCache
        let generation = sourceGeneration
        let itemID = activeItemID
        let accountID = activeSourceAccountID
        // Publishes "a cached page is being restored" so surfaces that would
        // otherwise paint a loading skeleton can hold instead. The restore reads from
        // disk off-actor, so on a revisited title it always finishes a turn or two
        // after the first frame — measured on device as the episode rail going
        // skeleton → cards on every open.
        isRestoringSnapshot = true
        let alternateKey = snapshotKey(for: navigationItemID)
        snapshotRestoreTask = Task { [weak self] in
            defer { self?.isRestoringSnapshot = false }
            var restored = await cache.snapshot(for: key)
            if restored == nil, alternateKey != key {
                restored = await cache.snapshot(for: alternateKey)
            }
            guard let snapshot = restored,
                  let self, !Task.isCancelled,
                  self.isCurrentSource(generation: generation, itemID: itemID, accountID: accountID) else { return }
            self.applySnapshotIfNotStale(snapshot)
        }
    }

    private func applySnapshotIfNotStale(_ snapshot: DetailSnapshotCache.Snapshot) {
        guard snapshot.item.id == activeItemID,
              snapshot.item.sourceAccountID == nil
                || snapshot.item.sourceAccountID == activeSourceAccountID else { return }
        // Older MediaBrowser snapshots can contain virtual episodes as loose children.
        var snapshot = snapshot
        if activeProvider?.kind.usesMediaBrowserAPI == true {
            snapshot.children.removeAll(where: \.isMetadataOnlyEpisode)
        }
        if state.value == nil && !hasPaintedFreshDetail {
            applySnapshot(snapshot)
        } else {
            adoptSnapshotEnrichments(snapshot)
        }
        presentationReadiness.hasRestoredMetadata = state.value != nil
    }

    /// Merges cached children/schedule/sources into the current state WITHOUT
    /// downgrading anything the live fetch already produced (each merge is guarded
    /// on the current value being empty/thinner).
    private func adoptSnapshotEnrichments(_ snapshot: DetailSnapshotCache.Snapshot) {
        retainSourceRejections(snapshot.item.rejectedSourceIDs)
        if case var .loaded(detail) = state {
            var enriched = Self.preservingConfirmedStreamFacts(
                in: detail.item,
                from: snapshot.item
            )
            if !hasPaintedFreshDetail {
                enriched.fillingMissingPresentation(from: snapshot.item)
            }
            if enriched != detail.item {
                detail.item = enriched
                publish(detail)
            }
        }
        if let detail = state.value, detail.children.isEmpty, !snapshot.children.isEmpty {
            listEvidence.children = .snapshot
            publish(Detail(
                item: detail.item,
                children: snapshot.children.map(tagged),
                childrenLoaded: true,
                upcomingSchedule: detail.upcomingSchedule ?? snapshot.upcomingSchedule,
                serverResumeEpisode: detail.serverResumeEpisode
            ))
        } else if var detail = state.value,
                  detail.upcomingSchedule == nil,
                  let upcomingSchedule = snapshot.upcomingSchedule {
            detail.upcomingSchedule = upcomingSchedule
            publish(detail)
        }
        // The live item can beat the disk read, in which case the restore takes the
        // "adopt enrichments" path above and the rail stayed empty until the live
        // season fetch landed — the placeholder pass a revisit should never show.
        // Fill the opening season from the snapshot when the live load has not
        // already produced one; bounded exactly like `applySnapshot`.
        if seasonEpisodes.isEmpty,
           let openingSeasonID = snapshotOpeningSeasonID(
               in: state.value?.children ?? snapshot.children
           ) {
            restoreSnapshotEpisodes(from: snapshot, for: openingSeasonID)
        }
        if sources.count <= 1, snapshot.sources.count > 1 {
            let restored = prunedToActiveAccounts(snapshot.sources)
            if restored.count > 1 {
                sources = restored
                applyUnifiedWatchState()
            }
        }
    }

    private func snapshotOpeningSeasonID(in children: [MediaItem]) -> String? {
        if seriesSelection.isConfigured {
            let seasons = children.filter { $0.kind == .season }
            let episodes = children.filter { $0.kind == .episode }
            return SeriesResume.openingSeasonID(
                seasons: seasons,
                episodes: episodes,
                selectedSeasonID: seriesSelection.selectedSeasonID,
                preserveSelection: seriesSelection.hasExplicitSeasonSelection,
                initialSeasonID: seriesSelection.initialSeasonID,
                initialEpisode: seriesSelection.initialEpisode,
                resumeEpisode: serverResumeEpisode
            )
        }
        return DetailOpeningSelection.openingSeasonID(
            children: children,
            resumeSeasonID: serverResumeEpisode?.seasonID
        )
    }

    private func restoreSnapshotEpisodes(from snapshot: DetailSnapshotCache.Snapshot, for seasonID: String) {
        guard let episodes = snapshot.seasonEpisodes[seasonID] else { return }
        listEvidence.seasons[seasonID] = .snapshot
        let mediaBrowser = activeProvider?.kind.usesMediaBrowserAPI == true
        let state = seasonState(for: seasonID)
        state.setEpisodes(episodes.lazy
            .filter { !mediaBrowser || !$0.isMetadataOnlyEpisode }
            .prefix(Self.maxRestoredEpisodesPerSeason)
            .map(tagged))
        state.setFromSnapshot(true)
        reconcileSeriesSelection()
    }

    /// Writes the current resolved detail (item + children + schedule + sources) to
    /// the persistent cache for instant restore next time. Coalesced to at most one
    /// in-flight write per view model (cancel-and-replace + short debounce): a burst
    /// of state changes during a single open would otherwise fire many full-snapshot
    /// encodes, saturating the cache I/O queue and starving the next page's read.
    /// Only persists once a full detail has been published so a half-loaded page
    /// never overwrites a richer snapshot.
    private func persistSnapshot() {
        guard let detail = state.value, !detail.item.id.isEmpty, !detail.childrenLoadFailed else { return }
        // Persist the episodes for the season this page shows, bounded.
        //
        // This used to be `[:]` — every snapshot was written without episodes — so the
        // restore path had nothing to paint and a revisited series always fetched its
        // rail again. Only one season is stored (the one just loaded, else the season
        // the page opens on) and only its first `maxRestoredEpisodesPerSeason`, because
        // this file is read back on the smallest supported device.
        let persistedSeasonID = lastLoadedSeasonID
            ?? DetailOpeningSelection.openingSeasonID(
                children: detail.children,
                resumeSeasonID: serverResumeEpisode?.seasonID
            )
        var persistedEpisodes: [String: [MediaItem]] = [:]
        if let persistedSeasonID, let episodes = seasonStates[persistedSeasonID]?.episodes {
            persistedEpisodes[persistedSeasonID] = Array(
                episodes.prefix(Self.maxRestoredEpisodesPerSeason)
            )
        }
        // Build the snapshot inside the detached task, not on the caller. Constructing
        // it here copied the item, its children and up to 80 episodes on the main
        // actor every time a season loaded, which is exactly the enter/exit churn the
        // viewer feels as a freeze when moving between seasons.
        let item = detail.item
        let children = detail.children
        let sourcesSnapshot = sources
        let schedule = detail.upcomingSchedule
        let key = snapshotKey
        let cache = snapshotCache
        pendingSnapshotWrite?.cancel()
        pendingSnapshotWrite = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            let snapshot = DetailSnapshotCache.Snapshot(
                item: item,
                children: children,
                seasonEpisodes: persistedEpisodes,
                sources: sourcesSnapshot,
                upcomingSchedule: schedule
            )
            await cache.store(snapshot, for: key)
        }
    }

    /// Ensures every episode carries the parent series' TMDb id under `SeriesTmdb`,
    /// plus the series' anime ids and an "Anime" genre when the show is anime. This
    /// is required for robust anime thumbnail/logo fallback (episodes rarely carry
    /// the show's anime ids/genre, so the series-banner fallback would otherwise
    /// misclassify them as non-anime and show nothing). Done here once per fetch to
    /// avoid per-focus remapping in the view layer.
    private func stampSeriesTMDb(into episodes: [MediaItem]) -> [MediaItem] {
        guard let seriesEpisodeContext else { return episodes }
        return seriesEpisodeContext.stamping(episodes)
    }

    /// Server metadata is independent of load completion and never delays Play.
    private func enrichRatings(
        for item: MediaItem, provider: any MediaProvider, sourceGeneration: UInt64
    ) async {
        let item = tagged(item)
        guard !item.usesProviderRatings else { return }
        if let server = provider as? any ServerRatingsProviding {
            startServerRatings(for: item, server: server, generation: sourceGeneration)
            return
        }
        let external = await ratingsProvider.ratings(for: item)
        guard !Task.isCancelled else { return }
        applyRatings(external, serverSupplied: false, itemID: item.id, generation: sourceGeneration)
    }

    private func startServerRatings(for item: MediaItem, server: any ServerRatingsProviding, generation: UInt64) {
        serverRatingsTask?.cancel()
        let externalProvider = ratingsProvider
        serverRatingsTask = Task { [weak self] in
            do {
                if let supplied = try await server.serverRatings(for: item) {
                    guard !Task.isCancelled else { return }
                    self?.applyRatings(supplied, serverSupplied: true, itemID: item.id, generation: generation)
                    return
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError),
                      error as? AppError != .cancelled else { return }
                PlozzLog.networking.error("Unable to read server-provided rating metadata.")
            }
            guard !Task.isCancelled else { return }
            let external = await externalProvider.ratings(for: item)
            guard !Task.isCancelled else { return }
            self?.applyRatings(external, serverSupplied: false, itemID: item.id, generation: generation)
        }
    }

    func waitForServerRatings() async {
        await serverRatingsTask?.value
    }

    private func applyRatings(
        _ ratings: [ExternalRating], serverSupplied: Bool, itemID: String, generation: UInt64
    ) {
        guard sourceGeneration == generation, serverSupplied || !ratings.isEmpty,
              case var .loaded(detail) = state, detail.item.id == itemID,
              !detail.item.usesProviderRatings else { return }
        if serverSupplied {
            detail.item.ratings = ratings
            detail.item.usesProviderRatings = true
        } else {
            detail.item.ratings = detail.item.ratings.mergedWithAuthoritative(ratings)
        }
        publish(detail)
        persistSnapshot()
    }

    private func startOpeningSeasonPrefetch(_ seasonID: String) {
        episodePrefetchTask?.cancel()
        episodePrefetchTask = Task { [weak self] in
            await self?.loadEpisodes(for: seasonID)
        }
    }

    /// Starts the external metadata (cast, overview, ratings text) fetch early.
    ///
    /// Cancellable and generation-guarded like the other speculative work: navigating
    /// away must not leave a fetch running against the next page's provider.
    private func startDetailMetadataEnrichment(for item: MediaItem, sourceGeneration: UInt64) {
        detailMetadataTask?.cancel()
        detailMetadataTask = Task { [weak self] in
            await self?.enrichDetailMetadata(for: item, sourceGeneration: sourceGeneration)
        }
    }

    private func enrichDetailMetadata(for item: MediaItem, sourceGeneration: UInt64) async {
        guard !Task.isCancelled,
              !DetailMetadataResolver.missingFields(in: item)
                .union(DetailMetadataResolver.refreshableTextFields(in: item)).isEmpty else { return }
        let enrichment = await detailMetadataResolver(item, metadataLanguage)
        guard !Task.isCancelled, self.sourceGeneration == sourceGeneration,
              case var .loaded(detail) = state, detail.item.id == item.id else { return }
        let enriched = DetailMetadataResolver.applying(enrichment, to: detail.item, refreshExternalText: true)
        guard enriched != detail.item else { return }
        detail.item = enriched
        publish(detail)
    }

    /// Confirms missing source facts with a bounded background probe.
    /// Initial detail rendering and playback never await this; a confirmed result
    /// only upgrades the already-visible technical badges and persisted snapshot.
    private func enrichSupplementalStreamFacts(
        for item: MediaItem,
        provider: any MediaProvider,
        sourceGeneration: UInt64
    ) async {
        let providerKind = provider.kind
        guard let provider = provider as? any SupplementalStreamFactsProviding else {
            return
        }
        if providerKind == .mediaShare {
            guard !SupplementalStreamProbeRequirements.missingNetworkFileFacts(in: item.mediaInfo).isEmpty else {
                return
            }
        } else if item.mediaInfo?.audio?.profile?.localizedCaseInsensitiveContains("atmos") == true,
           !(providerKind == .emby
                && SupplementalStreamProbeRequirements.missingEmbyFacts(in: item.mediaInfo).contains(.hdr10Plus)) {
            return
        }
        guard let facts = await provider.supplementalStreamFacts(for: item),
              !Task.isCancelled,
              self.sourceGeneration == sourceGeneration,
              case var .loaded(detail) = state,
              detail.item.id == item.id else {
            return
        }

        let enrichedItem = detail.item.applyingSupplementalStreamFacts(facts)
        detail.item = enrichedItem
        publish(detail)
        sources = sources.map { stampedPrimarySource($0, from: enrichedItem, preservingWatchState: true) }
        persistSnapshot()
    }

    private func startStreamProbeEnrichment(
        for item: MediaItem,
        provider: any MediaProvider,
        sourceGeneration: UInt64
    ) {
        let key = [
            provider.kind.rawValue,
            provider.session.server.id,
            item.id,
            item.mediaInfo?.sourceRevision ?? "-"
        ].joined(separator: "|")
        guard completedStreamProbeKey != key else { return }
        streamProbeTask?.cancel()
        streamProbeTask = Task(priority: .utility) { [weak self] in
            if Self.streamProbeDwellNanos > 0 {
                try? await Task.sleep(nanoseconds: Self.streamProbeDwellNanos)
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            await self.enrichSupplementalStreamFacts(
                for: item,
                provider: provider,
                sourceGeneration: sourceGeneration
            )
            guard !Task.isCancelled,
                  self.sourceGeneration == sourceGeneration else {
                return
            }
            self.completedStreamProbeKey = key
            self.streamProbeTask = nil
        }
    }

    /// Retains previously confirmed source facts only for the exact same
    /// provider source revision; a replaced file automatically loses the cached
    /// enrichment and is probed again.
    private static func preservingConfirmedStreamFacts(
        in fresh: MediaItem,
        from cached: MediaItem?
    ) -> MediaItem {
        if case let .catalog(revision) = fresh.filePresentationEvidence,
           let cached, cached.id == fresh.id, cached.kind == fresh.kind,
           cached.filePresentationEvidence == .resolved(revision) {
            var result = fresh
            result.versions = cached.versions
            result.mediaInfo = cached.mediaInfo
            result.filePresentationEvidence = cached.filePresentationEvidence
            return result
        }
        guard let cached,
              fresh.id == cached.id,
              let revision = fresh.mediaInfo?.sourceRevision,
              revision == cached.mediaInfo?.sourceRevision else {
            return fresh
        }
        var result = fresh
        if fresh.mediaInfo?.audio?.codec?.lowercased() == "eac3",
           cached.mediaInfo?.audio?.profile?.localizedCaseInsensitiveContains("atmos") == true {
            result = result.confirmingAtmos()
        }
        if SourceDynamicRange.providerHint(from: cached.mediaInfo) == .dolbyVision {
            result = result.applyingSupplementalStreamFacts(.init(videoRangeType: "DOVI"))
        } else if SourceDynamicRange.providerHint(from: cached.mediaInfo) == .hdr10Plus {
            result = result.confirmingHDR10Plus()
        }
        return result
    }

    /// Seeds ``sources`` from the merged card's references, stamping the *primary*
    /// source (the one this detail was loaded from) with the freshly-fetched
    /// versions and watch-state so the server picker and version picker are
    /// correct the instant the hero renders — before any alternate server is hit.
    /// Leaves `sources` empty for a single-server title (no picker shown).
    private func seedSources(from primary: MediaItem) {
        guard initialSources.count > 1 else {
            // Single-server card: nothing to seed from initialSources. But if a
            // snapshot restore (or earlier discovery) already populated a richer
            // sources list with same-account siblings or cross-server twins, do
            // NOT clobber it back to empty — that's how the version picker
            // disappeared on revisit until async discovery re-ran ~1s later.
            if sources.count <= 1 {
                sources = []
            } else {
                // Re-stamp just the primary entry with the freshly-fetched
                // watch-state and versions so the kept-from-snapshot picker
                // still reflects the latest from this server. Prune first so a
                // server disabled since the snapshot was written drops out.
                sources = prunedToActiveAccounts(sources)
                    .map { stampedPrimarySource($0, from: primary) }
                applyUnifiedWatchState()
            }
            return
        }
        // Prune any source whose owning account is no longer active (signed out
        // or excluded from the active profile) BEFORE seeding, exactly as the
        // cache-restore and single-server paths do — otherwise a merged card
        // built while a server was enabled would seed a picker entry the app
        // can't reach or switch to (`switchToSource`/enrichment already guard on
        // the resolver, so it would sit there dead). The active/primary source is
        // always retained by `prunedToActiveAccounts`.
        let activeSources = prunedToActiveAccounts(initialSources)
        guard activeSources.count > 1 else {
            // Pruning collapsed us to a single reachable server: no picker, same
            // contract as a single-server card above.
            sources = []
            return
        }
        sources = activeSources.map { source in
            guard source.itemID == primary.id,
                  source.accountID == activeSourceAccountID else { return source }
            var seeded = source
            // Single-file primary items report no intrinsic versions; synthesise
            // one so the combined version picker (across same-account siblings)
            // has a distinguishable entry for the primary's own file.
            seeded.versions = primary.versions.isEmpty
                ? [MediaVersion.synthesized(from: primary)]
                : primary.versions
            seeded.edition = primary.edition
            seeded.resumePosition = primary.resumePosition
            seeded.playedPercentage = primary.playedPercentage
            seeded.unwatchedEpisodeCount = primary.unwatchedEpisodeCount
            seeded.isPlayed = primary.isPlayed
            seeded.isFavorite = primary.isFavorite
            seeded.lastPlayedAt = primary.lastPlayedAt
            return Self.preservingEditionMetadata(in: seeded, from: source)
        }
        applyUnifiedWatchState()
    }

    /// Discovers other servers hosting this title (off the critical path) and folds
    /// them into ``sources`` so a single-server card (e.g. a Home row only one
    /// server surfaced) still gets a server picker. Idempotent: only updates when
    /// it actually finds *more* servers than are already known, so it never
    /// regresses a richer picker on an inconclusive lookup. Explicit rejections
    /// remove stale sources even if no alternate survives.
    private func startCrossServerDiscovery(for primary: MediaItem) {
        guard let resolver = crossServerSourceResolver else { return }
        let token = enrichmentGeneration
        crossServerDiscoveryTask?.cancel()
        crossServerDiscoveryTask = Task(priority: .utility) { [weak self] in
            // Gate the multi-server search fan-out behind the shared scheduler:
            // skipped entirely if a newer page has superseded this one, and capped
            // so at most a couple run app-wide.
            let discovered = await EnrichmentScheduler.shared.run(token: token) {
                await resolver(primary)
            }
            guard let discovered, !Task.isCancelled,
                  self?.enrichmentGeneration == token else { return }
            await self?.applyDiscoveredSources(discovered, primary: primary)
        }
    }

    private func sourceKey(_ source: MediaSourceRef) -> String {
        "\(source.accountID)#\(source.itemID)"
    }

    /// Drops picker sources whose owning account is no longer active — signed
    /// out, or excluded from the active profile via the "Use this server" toggle
    /// (such an account resolves no provider through `alternateProviderResolver`).
    /// The primary/active source is always retained so the page the user
    /// navigated to never loses its own entry. This is what keeps a disabled
    /// server from lingering in the picker when it's restored from a stale
    /// on-disk snapshot persisted while the server was still enabled. Repairs
    /// missing display labels using only each retained source's owning provider.
    private func prunedToActiveAccounts(_ candidate: [MediaSourceRef]) -> [MediaSourceRef] {
        candidate.compactMap { source in
            guard !rejectedSourceIDs.contains(source.id) else { return nil }
            let isActiveSource = source.accountID == activeSourceAccountID
            let provider = isActiveSource ? activeProvider : alternateProviderResolver(source.accountID)
            guard isActiveSource || provider != nil else { return nil }
            return Self.fillingSourceDisplayMetadata(in: source, provider: provider)
        }
    }

    private static func fillingSourceDisplayMetadata(
        in source: MediaSourceRef,
        from known: MediaSourceRef? = nil,
        provider: (any MediaProvider)? = nil
    ) -> MediaSourceRef {
        let known = known.flatMap {
            $0.accountID == source.accountID && $0.itemID == source.itemID ? $0 : nil
        }
        var result = source
        result.providerKind = result.providerKind ?? known?.providerKind ?? provider?.kind
        if nonblank(result.serverName) == nil {
            result.serverName = nonblank(known?.serverName) ?? nonblank(provider?.session.server.name)
        }
        if nonblank(result.accountName) == nil {
            result.accountName = nonblank(known?.accountName) ?? nonblank(provider?.session.userName)
        }
        return result
    }

    /// Stamps the primary source with the freshly-fetched detail so the picker and
    /// version list are correct for the server the user is already looking at.
    private func stampedPrimarySource(
        _ source: MediaSourceRef, from primary: MediaItem, preservingWatchState: Bool = false
    ) -> MediaSourceRef {
        guard source.accountID == activeSourceAccountID, source.itemID == primary.id else { return source }
        var seeded = source
        seeded.versions = primary.versions.isEmpty
            ? [MediaVersion.synthesized(from: primary)]
            : primary.versions
        seeded.edition = primary.edition
        if !preservingWatchState {
            seeded.resumePosition = primary.resumePosition
            seeded.playedPercentage = primary.playedPercentage
            seeded.unwatchedEpisodeCount = primary.unwatchedEpisodeCount
            seeded.isPlayed = primary.isPlayed
            seeded.hasBeenPlayed = primary.hasBeenPlayed
            seeded.isFavorite = primary.isFavorite
            seeded.lastPlayedAt = primary.lastPlayedAt
        }
        return Self.preservingEditionMetadata(in: seeded, from: source)
    }

    /// Sparse detail responses may omit editionTitle. Retain only metadata for
    /// the same owner and file; source-level fallback must not label new files.
    static func preservingEditionMetadata(
        in fresh: MediaSourceRef,
        from known: MediaSourceRef
    ) -> MediaSourceRef {
        guard fresh.accountID == known.accountID, fresh.itemID == known.itemID else { return fresh }
        let incoming = fresh.selectableVersions
        let previous = known.selectableVersions
        let matches = incoming.map { version -> MediaVersion? in
            guard version.sourceAccountID == fresh.accountID,
                  version.sourceItemID == fresh.itemID else { return nil }
            return previous.first { candidate in
                guard candidate.id == version.id else { return false }
                if version.playbackMediaSourceID != nil { return true }
                // Synthetic ids identify an item, not its replaceable lone file.
                if let revision = version.sourceMetadata?.sourceRevision {
                    return revision == candidate.sourceMetadata?.sourceRevision
                }
                guard let file = Self.nonblank(version.fileName) else { return false }
                return file == Self.nonblank(candidate.fileName)
            }
        }
        var result = fresh
        let freshEdition = nonblank(fresh.edition)
        result.edition = freshEdition
        result.versions = fresh.versions.enumerated().map { index, version in
            var restored = version
            restored.edition = nonblank(version.edition)
                ?? freshEdition
                ?? matches[index].flatMap { nonblank($0.edition) }
            return restored
        }
        if freshEdition == nil,
           let previousEdition = nonblank(known.edition),
           !incoming.isEmpty,
           matches.allSatisfy({ $0 != nil }),
           result.versions.allSatisfy({
               nonblank($0.edition)?.caseInsensitiveCompare(previousEdition) == .orderedSame
           }) {
            result.edition = previousEdition
        }
        return result
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private func applyDiscoveredSources(_ resolution: CrossServerSourceResolution, primary: MediaItem) async {
        var primary = primary
        if let latest = state.value?.item,
           latest.id == primary.id, latest.sourceAccountID == primary.sourceAccountID {
            primary = latest
        }
        retainSourceRejections(resolution.rejectedSourceIDs)
        if let accountID = activeSourceAccountID {
            rejectedSourceIDs.remove("\(accountID):\(primary.id)")
        }
        initialSources.removeAll { rejectedSourceIDs.contains($0.id) }
        var retained = sources.filter { !rejectedSourceIDs.contains($0.id) }
        let discovered = prunedToActiveAccounts(resolution.sources)
        guard !discovered.isEmpty || !resolution.rejectedSourceIDs.isEmpty else { return }
        if retained.isEmpty, let accountID = activeSourceAccountID, primary.locallyValidatedPlayableSource {
            retained = [stampedPrimarySource(
                Self.fillingSourceDisplayMetadata(
                    in: MediaSourceRef(accountID: accountID, itemID: primary.id, kind: primary.kind),
                    from: discovered.first { $0.accountID == accountID && $0.itemID == primary.id },
                    provider: activeProvider
                ),
                from: primary
            )]
        }
        var result: [MediaSourceRef]
        if retained.isEmpty {
            // Single-server card: take the discovered cross-server set wholesale,
            // stamping the primary with the detail we already fetched.
            result = discovered.map { stampedPrimarySource($0, from: primary) }
        } else {
            // Already had a (seeded) picker: union in any newly-found servers,
            // preserving existing order + already-enriched versions.
            result = retained
            // Rediscovery can repair sparse labels or change locality without
            // adding a source. Keep the live versions and per-account watch state.
            let discoveredByKey = Dictionary(
                discovered.map { (sourceKey($0), $0) },
                uniquingKeysWith: { first, next in
                    var combined = Self.fillingSourceDisplayMetadata(in: first, from: next)
                    combined.locality = first.locality ?? next.locality
                    return combined
                }
            )
            result = result.map { existing in
                guard let refreshed = discoveredByKey[sourceKey(existing)] else { return existing }
                var copy = Self.fillingSourceDisplayMetadata(in: existing, from: refreshed)
                copy.locality = refreshed.locality ?? existing.locality
                return copy
            }
            var keys = Set(result.map(sourceKey))
            for source in discovered where keys.insert(sourceKey(source)).inserted {
                result.append(source)
            }
        }
        // Metadata-only repairs must also reach the picker and snapshot cache.
        if result != sources || !resolution.rejectedSourceIDs.isEmpty {
            sources = result
            applyUnifiedWatchState()
            persistSnapshot()
        }
        // Discovery enriches the picker only. The visible page never changes server
        // after arrival; only an explicit user selection may call switchToSource.
        startAlternateSourceEnrichment(primaryID: primary.id)
    }

    private func retainSourceRejections(_ rejected: Set<String>) {
        guard !rejected.isEmpty else { return }
        if let item = state.value?.item {
            rejectedSourceIDs.formUnion(MediaItemMerger.rejectionsIncludingDependentSources(
                rejected, for: item, identitySources: identitySources
            ))
        } else {
            rejectedSourceIDs.formUnion(rejected)
        }
        if let account = activeSourceAccountID {
            rejectedSourceIDs.remove("\(account):\(activeItemID)")
        }
        initialSources.removeAll { rejectedSourceIDs.contains($0.id) }
        sources.removeAll { rejectedSourceIDs.contains($0.id) }
        if case var .loaded(detail) = state {
            detail.item.rejectedSourceIDs.formUnion(rejectedSourceIDs)
            detail.item.sources.removeAll { rejectedSourceIDs.contains($0.id) }
            publish(detail)
        }
        applyUnifiedWatchState()
    }

    private struct AlternateSourceRequest: Sendable {
        var sourceID: String
        var itemID: String
        var accountID: String
        var provider: any MediaProvider
    }

    private struct AlternateSourceUpdate: Sendable {
        var identity: MediaItem
        var sourceID: String
        var accountID: String
        var itemID: String
        var versions: [MediaVersion]
        var edition: String?
        var resumePosition: TimeInterval?
        var playedPercentage: Double?
        var unwatchedEpisodeCount: Int?
        var isPlayed: Bool
        var isFavorite: Bool
        var lastPlayedAt: Date?
    }

    // MARK: - Page-scoped series selection

    /// Enables page-scoped series target resolution for callers (such as the
    /// iOS/iPadOS detail page) whose episode browser lives inside a lazy scroll
    /// stack. Idempotent for repeated calls with the same navigation hints so it
    /// is safe at ViewModel creation and in `.task` lifecycles.
    public func configureSeriesSelection(
        initialSeasonID: String? = nil,
        initialEpisode: MediaItem? = nil
    ) {
        if seriesSelection.isConfigured,
           seriesSelection.initialSeasonID == initialSeasonID,
           seriesSelection.initialEpisode?.id == initialEpisode?.id {
            reconcileSeriesSelection()
            return
        }
        seriesSelection.isConfigured = true
        seriesSelection.initialSeasonID = initialSeasonID
        seriesSelection.initialEpisode = initialEpisode
        if seriesSelection.initialSourceGeneration == nil {
            seriesSelection.initialSourceGeneration = sourceGeneration
            seriesSelection.boundSourceGeneration = sourceGeneration
        }
        reconcileSeriesSelection()
    }

    /// Selects a season tab to browse in the episode rail without changing the
    /// resting hero Play target once resolved.
    public func selectSeriesSeason(_ seasonID: String) {
        seriesSelection.isConfigured = true
        if seriesSelection.initialSourceGeneration == nil {
            seriesSelection.initialSourceGeneration = sourceGeneration
            seriesSelection.boundSourceGeneration = sourceGeneration
        }
        if !seriesSelection.hasExplicitSeasonSelection {
            seriesSelection.hasExplicitSeasonSelection = true
        }
        seriesSelection.updateSelectedSeasonID(seasonID)
        reconcileSeriesSelection()
    }

    /// Retries loading a season whose episode fetch failed.
    public func retrySeriesSeason(_ seasonID: String) {
        seriesSelection.isConfigured = true
        let retryKey = "\(sourceGeneration):\(seasonID)"
        if seriesSelection.retriedFailedSeasonKey == retryKey {
            seriesSelection.retriedFailedSeasonKey = nil
        }
        seriesSelection.cancelLoadTask(for: seasonID)
        if seriesSelection.playResolution == .failed(seasonID: seasonID) {
            seriesSelection.updatePlayResolution(.pending)
        }
        ensureSeriesSeasonLoaded(seasonID, forceRefresh: true)
    }

    /// Reconciles ``seriesSelection`` with the latest loaded detail, resume
    /// state, cached/live season episodes, and source generation.
    internal func reconcileSeriesSelection() {
        guard seriesSelection.isConfigured else { return }

        if seriesSelection.boundSourceGeneration != sourceGeneration {
            seriesSelection.resetForSourceGeneration(sourceGeneration)
        }

        guard let detail = state.value, !isDiscoveryItem else {
            if isDiscoveryItem {
                seriesSelection.cancelLoadTask()
                seriesSelection.update(playResolution: .pending, railTargetID: nil)
                seriesSelection.updateSelectedSeasonID(nil)
            }
            return
        }

        let isInitialSource = seriesSelection.boundSourceGeneration == seriesSelection.initialSourceGeneration
        let effectiveInitialSeasonID = isInitialSource ? seriesSelection.initialSeasonID : nil
        let effectiveInitialEpisode = isInitialSource ? seriesSelection.initialEpisode : nil

        switch detail.item.kind {
        case .season:
            reconcileStandaloneSeasonSelection(
                detail: detail,
                initialEpisode: effectiveInitialEpisode,
                initialSeasonID: effectiveInitialSeasonID
            )
            return
        case .series:
            break
        default:
            return
        }

        if !detail.childrenLoaded {
            if seriesSelection.pendingSwitchTargetSE == nil,
               seriesSelection.resolvedSeasonID == nil,
               let seed = SeriesEpisodeEntry.openingSeed(
                   for: detail.item,
                   initialEpisode: effectiveInitialEpisode,
                   initialSeasonID: effectiveInitialSeasonID,
                   resumeEpisode: detail.serverResumeEpisode
               ) {
                seriesSelection.update(playResolution: .resolved(seed), railTargetID: seed.id)
            }
            return
        }

        let seasons = detail.children.filter { $0.kind == .season }
        let looseEpisodes = detail.children.filter { $0.kind == .episode }
        let isSnapshotChildren = listEvidence.children == .snapshot

        if seasons.isEmpty {
            seriesSelection.updateSelectedSeasonID(nil)
            if !looseEpisodes.isEmpty {
                let target: MediaItem?
                if let pendingSE = seriesSelection.pendingSwitchTargetSE {
                    target = DetailSeriesSelection.resolveSwitchedTarget(
                        season: pendingSE.season,
                        episode: pendingSE.episode,
                        in: looseEpisodes,
                        series: detail.item,
                        seasons: []
                    ) ?? DetailSeriesSelection.resolveTarget(
                        in: looseEpisodes,
                        series: detail.item,
                        seasons: [],
                        initialEpisode: effectiveInitialEpisode,
                        initialSeasonID: effectiveInitialSeasonID,
                        resumeEpisode: detail.serverResumeEpisode
                    )
                } else {
                    target = DetailSeriesSelection.resolveTarget(
                        in: looseEpisodes,
                        series: detail.item,
                        seasons: [],
                        initialEpisode: effectiveInitialEpisode,
                        initialSeasonID: effectiveInitialSeasonID,
                        resumeEpisode: detail.serverResumeEpisode
                    )
                }
                if let target {
                    seriesSelection.update(playResolution: .resolved(target), railTargetID: target.id)
                } else if !isSnapshotChildren {
                    seriesSelection.update(playResolution: .empty, railTargetID: nil)
                }
            } else if !isSnapshotChildren {
                if let resume = detail.serverResumeEpisode,
                   SeasonEpisodeList.isLibraryEpisode(resume, of: detail.item) {
                    seriesSelection.update(playResolution: .resolved(resume), railTargetID: resume.id)
                } else {
                    seriesSelection.update(playResolution: .empty, railTargetID: nil)
                }
            }
            return
        }

        let hasPendingSwitch = seriesSelection.pendingSwitchTargetSE != nil
        let explicitBrowsedSeasonID: String?
        if seriesSelection.hasExplicitSeasonSelection,
           let current = seriesSelection.selectedSeasonID,
           seasons.contains(where: { $0.id == current }) {
            explicitBrowsedSeasonID = current
        } else {
            if seriesSelection.hasExplicitSeasonSelection {
                seriesSelection.hasExplicitSeasonSelection = false
            }
            explicitBrowsedSeasonID = nil
        }

        let heroWaitingForResume = SeriesEpisodeEntry.waitsForResume(
            isResolving: isResolvingServerResume || isResolvingOpening,
            hasResumeSeed: detail.serverResumeEpisode != nil || hasPendingSwitch,
            hasExplicitSelection: effectiveInitialEpisode != nil || effectiveInitialSeasonID != nil
        )
        if heroWaitingForResume {
            // Load an explicitly browsed season immediately without bypassing
            // the hero's resume gate or fetching an unrelated default season.
            if let explicitBrowsedSeasonID {
                seriesSelection.updateSelectedSeasonID(explicitBrowsedSeasonID)
                reconcileBrowsedSeason(
                    browsedSeasonID: explicitBrowsedSeasonID,
                    detail: detail,
                    seasons: seasons,
                    initialEpisode: effectiveInitialEpisode,
                    initialSeasonID: effectiveInitialSeasonID,
                    allowPromotingHero: false
                )
            }
            return
        }

        let switchSeasonID = seriesSelection.pendingSwitchTargetSE.flatMap { target in
            seasons.first { $0.seasonNumber == target.season }?.id
        }
        let heroSeasonID = switchSeasonID ?? SeriesResume.openingSeasonID(
            seasons: seasons,
            episodes: looseEpisodes,
            selectedSeasonID: nil,
            preserveSelection: false,
            initialSeasonID: effectiveInitialSeasonID,
            initialEpisode: effectiveInitialEpisode,
            resumeEpisode: detail.serverResumeEpisode
        )

        let browsedSeasonID = explicitBrowsedSeasonID ?? heroSeasonID
        seriesSelection.updateSelectedSeasonID(browsedSeasonID)

        guard let heroSeasonID else {
            if !isSnapshotChildren {
                seriesSelection.update(playResolution: .empty, railTargetID: nil)
            }
            return
        }

        let heroOutcome = reconcileHeroSeason(
            heroSeasonID: heroSeasonID,
            browsedSeasonID: browsedSeasonID,
            isSwitchedTargetSeason: switchSeasonID == heroSeasonID,
            detail: detail,
            seasons: seasons,
            initialEpisode: effectiveInitialEpisode,
            initialSeasonID: effectiveInitialSeasonID
        )

        var preservedPromotedHero = false
        if (heroOutcome == .exhaustedEmpty || heroOutcome.isFailed),
           let promotedID = seriesSelection.resolvedSeasonID,
           seasons.contains(where: { $0.id == promotedID }),
           case .loaded(let promotedList) = seasonLoadState(for: promotedID),
           let promotedTarget = DetailSeriesSelection.resolveTarget(
               in: promotedList,
               series: detail.item,
               seasons: seasons,
               initialEpisode: nil,
               initialSeasonID: nil,
               resumeEpisode: detail.serverResumeEpisode
           ) {
            seriesSelection.updatePlayResolution(.resolved(promotedTarget))
            preservedPromotedHero = true
        }

        let allowBrowsedPromotion = !preservedPromotedHero
            && (heroOutcome == .exhaustedEmpty || heroOutcome.isFailed)
        if let browsedSeasonID, browsedSeasonID != heroSeasonID {
            reconcileBrowsedSeason(
                browsedSeasonID: browsedSeasonID,
                detail: detail,
                seasons: seasons,
                initialEpisode: effectiveInitialEpisode,
                initialSeasonID: effectiveInitialSeasonID,
                allowPromotingHero: allowBrowsedPromotion
            )
        }

        if heroOutcome == .exhaustedEmpty && !preservedPromotedHero {
            let promotedFromBrowsed = seriesSelection.resolvedSeasonID != nil
                && seriesSelection.resolvedSeasonID == browsedSeasonID
                && seriesSelection.playTarget != nil
            if !promotedFromBrowsed {
                seriesSelection.resolvedSeasonID = nil
                seriesSelection.updatePlayResolution(.empty)
                if browsedSeasonID == heroSeasonID {
                    seriesSelection.updateRailTargetID(nil)
                }
            }
        }
    }

    private enum HeroSeasonReconcileOutcome: Equatable {
        case resolved
        case pending
        case failed(String)
        case exhaustedEmpty

        var isFailed: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    private func reconcileStandaloneSeasonSelection(
        detail: Detail,
        initialEpisode: MediaItem?,
        initialSeasonID: String?
    ) {
        seriesSelection.updateSelectedSeasonID(nil)
        if !detail.childrenLoaded {
            if seriesSelection.pendingSwitchTargetSE == nil,
               seriesSelection.resolvedSeasonID == nil,
               let candidate = initialEpisode ?? detail.serverResumeEpisode,
               DetailSeriesSelection.isPlayableEpisode(candidate, in: detail.item) {
                seriesSelection.update(playResolution: .resolved(candidate), railTargetID: candidate.id)
            }
            return
        }
        let looseEpisodes = detail.children.filter { $0.kind == .episode }
        let isSnapshotChildren = listEvidence.children == .snapshot
        let target = DetailSeriesSelection.resolveTarget(
            in: looseEpisodes,
            series: detail.item,
            seasons: [],
            initialEpisode: initialEpisode,
            initialSeasonID: initialSeasonID,
            resumeEpisode: detail.serverResumeEpisode
        )
        if let target {
            seriesSelection.update(playResolution: .resolved(target), railTargetID: target.id)
        } else if !isSnapshotChildren {
            seriesSelection.update(playResolution: .empty, railTargetID: nil)
        }
    }

    private static let maxAutomaticHeroSeasonCandidates = 4

    private func orderedHeroCandidateSeasonIDs(
        startingWith heroSeasonID: String,
        in seasons: [MediaItem]
    ) -> [String] {
        var candidates = [heroSeasonID]
        let remaining = seasons.filter { $0.id != heroSeasonID }
        let regular = remaining.filter { ($0.seasonNumber ?? Int.max) > 0 }
        let specials = remaining.filter { ($0.seasonNumber ?? Int.max) <= 0 }
        for season in regular + specials {
            guard candidates.count < Self.maxAutomaticHeroSeasonCandidates else { break }
            candidates.append(season.id)
        }
        return candidates
    }

    private func reconcileHeroSeason(
        heroSeasonID: String,
        browsedSeasonID: String?,
        isSwitchedTargetSeason: Bool,
        detail: Detail,
        seasons: [MediaItem],
        initialEpisode: MediaItem?,
        initialSeasonID: String?
    ) -> HeroSeasonReconcileOutcome {
        let candidates = orderedHeroCandidateSeasonIDs(startingWith: heroSeasonID, in: seasons)
        var firstFailureSeasonID: String?

        for candidateSeasonID in candidates {
            let isPrimary = candidateSeasonID == heroSeasonID
            switch seasonLoadState(for: candidateSeasonID) {
            case .notLoaded:
                if isPrimary,
                   let seed = immediateHeroSeed(
                       for: candidateSeasonID,
                       detail: detail,
                       seasons: seasons,
                       initialEpisode: initialEpisode,
                       initialSeasonID: initialSeasonID
                   ) {
                    seriesSelection.resolvedSeasonID = candidateSeasonID
                    seriesSelection.updatePlayResolution(.resolved(seed))
                    if browsedSeasonID == candidateSeasonID {
                        seriesSelection.updateRailTargetID(seed.id)
                    }
                }
                ensureSeriesSeasonLoaded(candidateSeasonID, forceRefresh: false)
                return .pending

            case .loaded(let seasonList):
                let isSnapshot = seasonStates[candidateSeasonID]?.isFromSnapshot == true
                let target: MediaItem?
                if isPrimary, isSwitchedTargetSeason, let pendingSE = seriesSelection.pendingSwitchTargetSE {
                    target = DetailSeriesSelection.resolveSwitchedTarget(
                        season: pendingSE.season,
                        episode: pendingSE.episode,
                        in: seasonList,
                        series: detail.item,
                        seasons: seasons
                    ) ?? DetailSeriesSelection.resolveTarget(
                        in: seasonList,
                        series: detail.item,
                        seasons: seasons,
                        initialEpisode: initialEpisode,
                        initialSeasonID: initialSeasonID,
                        resumeEpisode: detail.serverResumeEpisode
                    )
                } else {
                    target = DetailSeriesSelection.resolveTarget(
                        in: seasonList,
                        series: detail.item,
                        seasons: seasons,
                        initialEpisode: isPrimary ? initialEpisode : nil,
                        initialSeasonID: isPrimary ? initialSeasonID : nil,
                        resumeEpisode: detail.serverResumeEpisode
                    )
                }

                if let target {
                    seriesSelection.resolvedSeasonID = candidateSeasonID
                    seriesSelection.updatePlayResolution(.resolved(target))
                    if !isPrimary && !seriesSelection.hasExplicitSeasonSelection {
                        seriesSelection.updateSelectedSeasonID(candidateSeasonID)
                        seriesSelection.updateRailTargetID(target.id)
                    } else if browsedSeasonID == candidateSeasonID {
                        seriesSelection.updateRailTargetID(target.id)
                    }
                    if isSnapshot {
                        ensureSeriesSeasonLoaded(candidateSeasonID, forceRefresh: false)
                    }
                    return .resolved
                }

                if isSnapshot {
                    ensureSeriesSeasonLoaded(candidateSeasonID, forceRefresh: false)
                    return .pending
                }

                // Authoritatively empty candidate season; continue sequentially to
                // the next bounded candidate rather than suppressing series Play.
                continue

            case .failed:
                if seriesSelection.activeLoadTasks[candidateSeasonID] != nil {
                    return .pending
                }
                if isPrimary {
                    let retryKey = "\(sourceGeneration):\(candidateSeasonID)"
                    if !seasonLoadingSuspended, seriesSelection.retriedFailedSeasonKey != retryKey {
                        seriesSelection.retriedFailedSeasonKey = retryKey
                        ensureSeriesSeasonLoaded(candidateSeasonID, forceRefresh: true)
                        return .pending
                    }
                    if seriesSelection.playTarget == nil {
                        seriesSelection.updatePlayResolution(.failed(seasonID: candidateSeasonID))
                        if browsedSeasonID == candidateSeasonID {
                            seriesSelection.updateRailTargetID(nil)
                        }
                    }
                    return .failed(candidateSeasonID)
                }
                if firstFailureSeasonID == nil {
                    firstFailureSeasonID = candidateSeasonID
                }
            }
        }

        if let failedID = firstFailureSeasonID {
            if seriesSelection.playTarget == nil {
                seriesSelection.updatePlayResolution(.failed(seasonID: failedID))
            }
            return .failed(failedID)
        }
        return .exhaustedEmpty
    }

    private func reconcileBrowsedSeason(
        browsedSeasonID: String,
        detail: Detail,
        seasons: [MediaItem],
        initialEpisode: MediaItem?,
        initialSeasonID: String?,
        allowPromotingHero: Bool
    ) {
        switch seasonLoadState(for: browsedSeasonID) {
        case .notLoaded:
            ensureSeriesSeasonLoaded(browsedSeasonID, forceRefresh: false)
        case .loaded(let seasonList):
            let railTarget = DetailSeriesSelection.resolveTarget(
                in: seasonList,
                series: detail.item,
                seasons: seasons,
                initialEpisode: initialEpisode,
                initialSeasonID: initialSeasonID,
                resumeEpisode: detail.serverResumeEpisode
            )
            seriesSelection.updateRailTargetID(railTarget?.id)
            if allowPromotingHero {
                if let railTarget {
                    seriesSelection.resolvedSeasonID = browsedSeasonID
                    seriesSelection.updatePlayResolution(.resolved(railTarget))
                } else if seriesSelection.resolvedSeasonID == browsedSeasonID {
                    seriesSelection.resolvedSeasonID = nil
                }
            }
            if seasonStates[browsedSeasonID]?.isFromSnapshot == true {
                ensureSeriesSeasonLoaded(browsedSeasonID, forceRefresh: false)
            }
        case .failed:
            seriesSelection.updateRailTargetID(nil)
        }
    }

    /// Returns a verified same-source episode seed for `heroSeasonID` when one
    /// is already known (e.g. live server resume or navigation-provided initial
    /// episode) so the Play button can appear immediately while the full season
    /// list loads.
    private func immediateHeroSeed(
        for heroSeasonID: String,
        detail: Detail,
        seasons: [MediaItem],
        initialEpisode: MediaItem?,
        initialSeasonID: String?
    ) -> MediaItem? {
        guard seriesSelection.pendingSwitchTargetSE == nil,
              let seed = SeriesEpisodeEntry.openingSeed(
                  for: detail.item,
                  initialEpisode: initialEpisode,
                  initialSeasonID: initialSeasonID,
                  resumeEpisode: detail.serverResumeEpisode
              ) else { return nil }
        let seasonNumber = seasons.first { $0.id == heroSeasonID }?.seasonNumber
        if let candidateSeasonID = seed.seasonID {
            return candidateSeasonID == heroSeasonID ? seed : nil
        }
        if let seasonNumber, let candidateNumber = seed.seasonNumber {
            return candidateNumber == seasonNumber ? seed : nil
        }
        return seed
    }

    private func ensureSeriesSeasonLoaded(_ seasonID: String, forceRefresh: Bool) {
        guard !seasonLoadingSuspended else { return }
        if !forceRefresh, seriesSelection.activeLoadTasks[seasonID] != nil {
            return
        }
        let generation = sourceGeneration
        let token = UUID()
        seriesSelection.cancelLoadTask(for: seasonID)
        seriesSelection.activeLoadTokens[seasonID] = token
        let task = Task { [weak self] in
            guard let self else { return }
            await self.loadEpisodes(for: seasonID, forceRefresh: forceRefresh)
            guard !Task.isCancelled,
                  self.sourceGeneration == generation,
                  self.seriesSelection.activeLoadTokens[seasonID] == token else { return }
            self.seriesSelection.activeLoadTasks.removeValue(forKey: seasonID)
            self.seriesSelection.activeLoadTokens.removeValue(forKey: seasonID)
            self.reconcileSeriesSelection()
        }
        seriesSelection.activeLoadTasks[seasonID] = task
    }

    /// Starts best-effort alternate-server enrichment off the critical path with a
    /// bounded concurrent fan-out, then applies all resolved updates in one batch.
    private func startAlternateSourceEnrichment(primaryID: String) {
        guard sources.count > 1 else { return }
        let token = enrichmentGeneration
        let requests: [AlternateSourceRequest] = sources.compactMap { source in
            guard source.itemID != primaryID || source.accountID != activeSourceAccountID,
                  let provider = alternateProviderResolver(source.accountID) else { return nil }
            return AlternateSourceRequest(
                sourceID: source.id,
                itemID: source.itemID,
                accountID: source.accountID,
                provider: provider
            )
        }
        guard !requests.isEmpty else { return }

        alternateSourceEnrichmentTask = Task(priority: .utility) { [weak self] in
            // Gate behind the shared scheduler so a superseded page's alternate
            // fetches are skipped and total background concurrency stays bounded.
            let result = await EnrichmentScheduler.shared.run(token: token) {
                await Self.fetchAlternateSourceUpdates(
                    requests,
                    maxConcurrent: Self.alternateSourceFanoutLimit
                )
            }
            guard let result, !Task.isCancelled,
                  self?.enrichmentGeneration == token else { return }
            await self?.applyAlternateSourceUpdates(
                result.updates,
                unreachableAccountIDs: result.unreachableAccountIDs,
                primaryID: primaryID
            )
        }
    }

    /// A batch of resolved alternate-source metadata plus the set of accounts whose
    /// fetch failed (offline / unreachable).
    private struct AlternateSourceEnrichmentResult: Sendable {
        var updates: [AlternateSourceUpdate]
        var unreachableAccountIDs: Set<String>
    }

    /// Fetches alternate-server copies concurrently (bounded), preserving
    /// first-seen source order in the resulting updates. When an alternate item
    /// has no intrinsic ``MediaItem/versions`` (a single-file item, which is the
    /// common case for same-account duplicate movies), one is **synthesised**
    /// from its `mediaInfo` so the version picker has a distinguishable entry
    /// for it carrying the backing item id.
    private nonisolated static func fetchAlternateSourceUpdates(
        _ requests: [AlternateSourceRequest],
        maxConcurrent: Int
    ) async -> AlternateSourceEnrichmentResult {
        guard !requests.isEmpty else {
            return AlternateSourceEnrichmentResult(updates: [], unreachableAccountIDs: [])
        }
        let concurrency = max(1, min(maxConcurrent, requests.count))
        return await withTaskGroup(of: (Int, AlternateSourceUpdate?).self) { group in
            var nextIndex = 0
            func makeTask(index: Int, request: AlternateSourceRequest) {
                group.addTask {
                    guard let alt = try? await request.provider.item(id: request.itemID),
                          alt.id == request.itemID,
                          alt.sourceAccountID == nil || alt.sourceAccountID == request.accountID else {
                        return (index, nil)
                    }
                    let tagged = alt.taggingSource(request.accountID)
                    let versions = tagged.versions.isEmpty
                        ? [MediaVersion.synthesized(from: tagged)]
                        : tagged.versions
                    return (index, AlternateSourceUpdate(
                        identity: MediaItem(
                            id: tagged.id, title: tagged.title, kind: tagged.kind,
                            productionYear: tagged.productionYear, providerIDs: tagged.providerIDs,
                            sourceAccountID: tagged.sourceAccountID
                        ),
                        sourceID: request.sourceID,
                        accountID: request.accountID,
                        itemID: request.itemID,
                        versions: versions,
                        edition: tagged.edition,
                        resumePosition: tagged.resumePosition,
                        playedPercentage: tagged.playedPercentage,
                        unwatchedEpisodeCount: tagged.unwatchedEpisodeCount,
                        isPlayed: tagged.isPlayed,
                        isFavorite: tagged.isFavorite,
                        lastPlayedAt: tagged.lastPlayedAt
                    ))
                }
            }
            for _ in 0..<concurrency {
                let index = nextIndex
                nextIndex += 1
                makeTask(index: index, request: requests[index])
            }

            var byIndex: [Int: AlternateSourceUpdate] = [:]
            var unreachable: Set<String> = []
            while let (index, update) = await group.next() {
                if let update {
                    byIndex[index] = update
                } else {
                    // A nil result means item(id:) threw — that server is offline /
                    // unreachable. Flag its account so the picker can grey it out.
                    unreachable.insert(requests[index].accountID)
                }
                if nextIndex < requests.count {
                    let queuedIndex = nextIndex
                    nextIndex += 1
                    makeTask(index: queuedIndex, request: requests[queuedIndex])
                }
            }
            return AlternateSourceEnrichmentResult(
                updates: requests.indices.compactMap { byIndex[$0] },
                unreachableAccountIDs: unreachable
            )
        }
    }

    /// Applies alternate-source metadata updates in one publish to minimise
    /// repeated main-actor churn while preserving unified watch-state behaviour.
    /// Also records which alternate servers were unreachable so the picker greys
    /// them out.
    private func applyAlternateSourceUpdates(
        _ updates: [AlternateSourceUpdate],
        unreachableAccountIDs: Set<String>,
        primaryID: String
    ) {
        guard case let .loaded(detail) = state, detail.item.id == primaryID else { return }
        // A previously-offline server that now resolves drops out of the set; a
        // newly-failed one is added. Never flag the active source (it loaded).
        var offline = unreachableSourceAccountIDs
        offline.subtract(updates.compactMap { update in
            sources.first(where: { $0.id == update.sourceID })?.accountID
        })
        offline.formUnion(unreachableAccountIDs)
        offline.remove(activeSourceAccountID ?? "")
        if offline != unreachableSourceAccountIDs {
            unreachableSourceAccountIDs = offline
        }
        var updatedSources = sources
        var changed = false
        var evidence = [detail.item]
        var rejected = Set<String>()
        for update in updates {
            guard let index = updatedSources.firstIndex(where: {
                $0.id == update.sourceID && $0.accountID == update.accountID && $0.itemID == update.itemID
            }) else { continue }
            guard update.identity.kind == detail.item.kind,
                  !evidence.contains(where: { MediaItemMerger.plausiblyContradicts($0, update.identity) }) else {
                rejected.insert(update.sourceID)
                continue
            }
            evidence.append(update.identity)
            var source = updatedSources[index]
            if !playbackInventoryState.authoritativeSourceIDs.contains(source.id) {
                source.versions = update.versions
                source.edition = update.edition
            }
            source.resumePosition = update.resumePosition
            source.playedPercentage = update.playedPercentage
            source.unwatchedEpisodeCount = update.unwatchedEpisodeCount
            source.isPlayed = update.isPlayed
            source.isFavorite = update.isFavorite
            source.lastPlayedAt = update.lastPlayedAt
            source = Self.preservingEditionMetadata(in: source, from: updatedSources[index])
            if source != updatedSources[index] {
                updatedSources[index] = source
                changed = true
            }
        }
        guard changed || !rejected.isEmpty else { return }
        sources = updatedSources
        retainSourceRejections(rejected)
        applyUnifiedWatchState()
        persistSnapshot()
    }

    /// Folds every known source's watch-state into one most-recent-wins state and
    /// stamps it onto the loaded detail, so a merged title's hero shows unified
    /// progress (e.g. 4 min watched on server A even when primary-backed by B).
    private func applyUnifiedWatchState() {
        sources = sources.map { applyingDetailWatchMutations(to: $0) }
        guard !sources.isEmpty, case var .loaded(detail) = state else { return }
        detail.item.sources = sources
        detail.item.rejectedSourceIDs.formUnion(rejectedSourceIDs)
        if let history = activeProvider?.trackerWatchHistory, history.enabled {
            detail.item = history.project(detail.item)
            sources = detail.item.sources
            publish(detail)
            return
        }
        let unified = MediaItemMerger.unifiedWatchState(from: sources)
        detail.item.resumePosition = unified.resumePosition
        detail.item.playedPercentage = unified.playedPercentage
        detail.item.unwatchedEpisodeCount = unified.unwatchedEpisodeCount
        detail.item.isPlayed = unified.isPlayed
        detail.item.lastPlayedAt = unified.lastPlayedAt
        detail.item = applyingDetailWatchMutations(to: detail.item)
        publish(detail)
    }

    /// Label for the primary action button, reflecting resume vs. play.
    public func playButtonTitle(for item: MediaItem) -> LocalizedStringResource {
        item.playActionTitle
    }
}

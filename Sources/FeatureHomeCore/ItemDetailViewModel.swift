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

/// Failed requests and genuinely empty seasons both cache an empty array to avoid fetching on every
/// focus change. Only a successful listing proves emptiness.
public enum SeasonLoadState: Equatable, Sendable {
    case notLoaded
    case loaded([MediaItem])
    case failed

    public var authoritativeEpisodes: [MediaItem]? {
        if case let .loaded(episodes) = self { return episodes }
        return nil
    }
}

@MainActor
@Observable
public final class SeasonEpisodesState {
    public let seasonID: String
    public private(set) var episodes: [MediaItem]?
    fileprivate var catalogPreviews: [UpcomingEpisode] = []
    public private(set) var loadFailed = false
    public private(set) var isFromSnapshot = false

    public init(seasonID: String) {
        self.seasonID = seasonID
    }

    public var loadState: SeasonLoadState {
        if loadFailed { return .failed }
        return episodes.map(SeasonLoadState.loaded) ?? .notLoaded
    }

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

@MainActor
@Observable
public final class ItemDetailViewModel {
    public struct Detail: Equatable, Sendable {
        public var item: MediaItem
        public var children: [MediaItem]
        public var childrenLoaded: Bool = false
        public var childrenLoadFailed: Bool = false
        public var collectionMembersState: LoadState<Int>?
        public var upcomingSchedule: SeriesScheduleRecord?
        public var externalAvailability: ExternalTitleAvailability?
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

    @ObservationIgnored public private(set) var isRestoringSnapshot = false
    @ObservationIgnored private var collectionLoadGeneration: UInt64 = 0

    private var discoveryTrailer: MediaItem?

    private var resolvedTrailers: LoadState<[MediaItem]> = .loading
    public var isTrailerLookupPending: Bool {
        guard resolvedTrailers.isLoading, state.value?.item.kind != .collection else { return false }
        return isDiscoveryItem ? trailerPolicy.allowsYouTube : trailerPolicy.allowsServerTrailers
    }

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

    private var resolvedExtrasState: LoadState<[MediaExtra]> = .idle
    public private(set) var extrasState: LoadState<[MediaExtra]> {
        get {
            guard case .loaded(let extras) = resolvedExtrasState else { return resolvedExtrasState }
            let allowed = extras.filter { !$0.item.isTrailer || trailerPolicy.allows($0.item) }
            return allowed.isEmpty ? .empty : .loaded(allowed)
        }
        set { resolvedExtrasState = newValue }
    }

    @ObservationIgnored private var seasonStates: [String: SeasonEpisodesState] = [:]

    public func seasonState(for seasonID: String) -> SeasonEpisodesState {
        if let existing = seasonStates[seasonID] { return existing }
        let created = SeasonEpisodesState(seasonID: seasonID)
        seasonStates[seasonID] = created
        return created
    }

    public var seasonEpisodes: [String: [MediaItem]] {
        seasonStates.compactMapValues(\.episodes)
    }

    private func clearSeasonEpisodes() {
        for state in seasonStates.values {
            state.catalogPreviews = []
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
    @ObservationIgnored private var seasonWatchMutations: [MediaItemMutation] = []
    @ObservationIgnored private var detailWatchMutations: [(mutation: MediaItemMutation, date: Date)] = []
    /// Plex and Jellyfin season counts reflect completed episodes and can miss partial
    /// progress. Use the server's Continue Watching feed to choose the resume episode.
    public var serverResumeEpisode: MediaItem? { state.value?.serverResumeEpisode }
    private let resumeResolution = SeriesResumeResolution()
    public var isResolvingServerResume: Bool { resumeResolution.isResolving }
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
    private nonisolated(unsafe) var seasonLoads: [String: SeasonLoad] = [:]
    /// Waiters may follow a replacement load after reload, but not after suspension or a source
    /// switch, even if the original source becomes active again.
    private var seasonLoadGeneration: UInt64 = 0
    private var lastNonRetrySeasonLoadGeneration: UInt64 = 0
    private var seasonLoadingSuspended = false
    private var seasonLoadingResumeSourceGeneration: UInt64?
    private let seasonEpisodeRosters = SeasonEpisodeRosterModel()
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

    public enum MovieStreamCheck: Equatable {
        case checking, failed, unavailable
    }

    public var unavailableMovieRelease: ExternalTitleAvailability? { playbackInventoryState.movieRelease }

    public func loadUnavailableMovieRelease(for item: MediaItem) async {
        guard movieStreamCheck(for: item) == .unavailable, !Task.isCancelled else { return }
        let generation = sourceGeneration
        let availability = await movieAvailabilityResolver(item, availabilityRegionCode)
        guard !Task.isCancelled, isStillLoaded(item, sourceGeneration: generation),
              movieStreamCheck(for: item) == .unavailable else { return }
        playbackInventoryState.movieRelease = availability.releaseDatesAvailable == false ? nil : availability
    }

    public func movieStreamCheck(for item: MediaItem) -> MovieStreamCheck? {
        guard item.kind == .movie, item.id == activeItemID, !isDiscoveryItem,
              item.locallyValidatedPlayableSource, !item.opensExternalSource,
              activeProvider?.kind == .jellyfin, activeProvider?.playbackInventoryRequiresEnrichment == true,
              item.sourceAccountID == nil || item.sourceAccountID == activeSourceAccountID else { return nil }
        if hasNoPlaybackStreams(for: item) { return .unavailable }
        guard case .streamPointer = item.filePresentationEvidence else {
            return state.value?.childrenLoaded == false && item.versions.isEmpty
                && item.mediaInfo == nil && item.filePresentationEvidence == nil ? .checking : nil
        }
        return playbackInventoryState.failedMovieCheckID == item.id ? .failed : .checking
    }

    public func checkMovieStreams(for item: MediaItem) async {
        guard case .streamPointer = item.filePresentationEvidence,
              state.value?.item.filePresentationEvidence == item.filePresentationEvidence,
              let check = movieStreamCheck(for: item), check != .unavailable, !Task.isCancelled else { return }
        let generation = sourceGeneration
        playbackInventoryState.failedMovieCheckID = nil
        do {
            _ = try await loadPlaybackVersions(for: item)
        } catch {
            guard generation == sourceGeneration, !Task.isCancelled, !(error is CancellationError),
                  (error as? AppError) != .cancelled, (error as? StreamingQualityError) != .noStreams else { return }
            playbackInventoryState.failedMovieCheckID = item.id
            _ = PlaybackVersionChoiceModel.reportFailure(error, stage: "movie-availability")
        }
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
    private var seriesEpisodeContext: SeriesEpisodeContext?

    public private(set) var preselectedSeasonID: String?

    public var themeMusicPlaybackID: String? {
        guard !isDiscoveryItem, let activeProvider,
              case let .loaded(detail) = state,
              detail.item.kind == .movie || detail.item.kind == .series else {
            return nil
        }
        return "\(activeSourceAccountID ?? activeProvider.kind.rawValue):\(activeItemID)"
    }

    public var isLibraryOriginPinned: Bool {
        originSourceAccountID != nil
    }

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
    public private(set) var isDiscoveryItem: Bool
    private let discoveryStatusRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
    /// The metadata roster can include missing or unaired episodes. Keep it out of playable
    /// episode snapshots and downloads.
    private let seasonEpisodeRosterLoader:
        (@Sendable (MediaItem, Int) async -> SeasonEpisodeRosterResult)?
    private let seasonOverviewLoader: SeasonOverviewLoader?
    @ObservationIgnored private var externalMetadataResolver:
        @Sendable (MediaItem, String) async -> ExternalTitleMetadata
    private let availabilityRegionCode: String
    private let movieAvailabilityResolver: @Sendable (MediaItem, String) async -> ExternalTitleAvailability

    private var activeProvider: (any MediaProvider)? {
        didSet {
            if oldValue?.trackerWatchHistory !== activeProvider?.trackerWatchHistory { observeWatchHistory() }
        }
    }
    private var activeItemID: String
    private var activeSourceAccountID: String?
    private let editionOpeningSource: MediaItemSourceIdentity?
    private let openingEdition: String?
    private var sourceGeneration: UInt64 = 0
    @ObservationIgnored private var returnRefreshGeneration: UInt64 = 0
    private let onlineTrailerResolver: OnlineTrailerResolving
    private let playableVideoIDResolver: PlayableTrailerResolving
    private let trailerCache: TrailerResolutionCache
    private let sourceAccountID: String?

    public let originSourceAccountID: String?

    private var initialSources: [MediaSourceRef]
    @ObservationIgnored private var rejectedSourceIDs: Set<String>
    private let alternateProviderResolver: (String) -> (any MediaProvider)?

    private let crossServerSourceResolver: (@Sendable (MediaItem) async -> CrossServerSourceResolution)?
    private let identitySources: (MediaItem) -> [MediaSourceRef]

    public private(set) var sources: [MediaSourceRef] = []

    public var playbackSources: [MediaSourceRef] {
        guard var item = state.value?.item else { return initialSources }
        item.sources = sources.isEmpty ? initialSources.map { stampedPrimarySource($0, from: item) } : sources
        return activeProvider?.projectingWatchHistory(item).sources ?? item.sources
    }

    public private(set) var unreachableSourceAccountIDs: Set<String> = []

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

    /// Seerr may see only one library server, so check every known copy before offering a
    /// season request.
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
    // `nonisolated(unsafe)` so the nonisolated `deinit` can cancel these handles.
    // All mutations occur on the main actor. Only deinit cancels off actor, after the last
    // reference is gone.
    private nonisolated(unsafe) var alternateSourceEnrichmentTask: Task<Void, Never>?
    private nonisolated(unsafe) var crossServerDiscoveryTask: Task<Void, Never>?
    private nonisolated(unsafe) var snapshotRestoreTask: Task<Void, Never>?
    private nonisolated(unsafe) var serverRatingsTask: Task<Void, Never>?
    private nonisolated(unsafe) var relatedTitlesTask: Task<Void, Never>?
    @ObservationIgnored private var relatedTitlesItem: MediaItem?
    @ObservationIgnored private var hasPaintedFreshDetail = false
    private nonisolated(unsafe) var pendingSnapshotWrite: Task<Void, Never>?
    private static let alternateSourceFanoutLimit = 3

    private static let isRunningUnderTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil

    private static var enrichmentDwellNanos: UInt64 { isRunningUnderTests ? 0 : 800_000_000 }
    private static var streamProbeDwellNanos: UInt64 {
        isRunningUnderTests ? 0 : 2_300_000_000
    }

    private nonisolated(unsafe) var enrichmentTask: Task<Void, Never>?
    @ObservationIgnored private var detailMetadataTask: Task<Void, Never>?
    @ObservationIgnored private var episodePrefetchTask: Task<Void, Never>?
    private struct CompletedLoadSource: Equatable {
        let generation: UInt64
        let itemID: String
        let accountID: String?
    }
    @ObservationIgnored private var completedLoadSource: CompletedLoadSource?
    /// Hiding a page can cancel its metadata fetch without cancelling load itself, so an
    /// uncancelled load does not prove enrichment finished.
    @ObservationIgnored private var enrichmentSuspendedDuringLoad = false
    @ObservationIgnored private var watchChangeCount: UInt64 = 0
    @ObservationIgnored private var refreshedWatchChangeCount: UInt64 = 0
    @ObservationIgnored private var openingSeasonPrefetchID: String?
    @ObservationIgnored private var lastLoadedSeasonID: String?
    @ObservationIgnored private var activeSeasonID: String?
    @ObservationIgnored public private(set) var extrasDeferred = false
    private struct DeferredExtrasContext {
        let item: MediaItem
        let children: [MediaItem]
        let provider: any MediaProvider
        let sourceGeneration: UInt64
    }
    @ObservationIgnored private var pendingExtrasContext: DeferredExtrasContext?
    private nonisolated(unsafe) var deferredExtrasTask: Task<Void, Never>?
    @ObservationIgnored private let initialSeasonRedirect: (seasonID: String, seriesID: String)?
    private let prefetchesOpeningSeason: Bool
    private nonisolated(unsafe) var streamProbeTask: Task<Void, Never>?
    @ObservationIgnored private var completedStreamProbeKey: String?
    private var enrichmentItem: MediaItem?
    @ObservationIgnored private var enrichmentComplete = false
    private var enrichmentGeneration: UInt64 = 0

    public let relatedTitlesLoader: RelatedTitlesLoader?
    private let snapshotCache: DetailSnapshotCache
    @ObservationIgnored public private(set) var metadataLanguage: String
    @ObservationIgnored private var openingResolver: (@MainActor () async throws -> DetailOpeningResolution)?
    @ObservationIgnored private var isResolvingOpening = false
    private let discoverySeed: MediaItem?
    private let usesDefaultExternalMetadataResolver: Bool
    @ObservationIgnored private var nativeDetailItem: MediaItem?
    private let presentationReadiness = DetailPresentationReadiness()
    public private(set) var artworkSourceIsReady: Bool {
        get { presentationReadiness.artworkSourceIsReady }
        set { presentationReadiness.artworkSourceIsReady = newValue }
    }
    public var metadataIsReady: Bool { presentationReadiness.metadataIsReady }
    @ObservationIgnored private var interruptedLanguageSeasonIDs: Set<String> = []
    static let maxRestoredEpisodesPerSeason = 80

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
        movieAvailabilityResolver: @escaping @Sendable (MediaItem, String) async -> ExternalTitleAvailability = {
            await ExternalTitleMetadataResolver.shared.availability(for: $0, regionCode: $1)
        },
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
        self.movieAvailabilityResolver = movieAvailabilityResolver
        // Local shares key resume and watched state by account. Losing the origin on an
        // untagged item can route writes to the primary server instead.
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

    public static let defaultOnlineTrailerResolver: OnlineTrailerResolving = { item in
        await OnlineTrailerSource.trailers(for: item)
    }

    public static let defaultPlayableVideoIDResolver: PlayableTrailerResolving = { candidates in
        candidates.first { MediaItem.youTubeVideoID(fromURL: $0) == $0 }
    }

    private static let trailerDiagEnabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["SCRUB_DIAG"] == "1" || env["SEEK_DIAG"] == "1"
    }()
    private static func trailerDiag(_ message: String) {   // l10n:content — diagnostic log text
        guard trailerDiagEnabled else { return }
        FileHandle.standardOutput.write(Data(("PLZTRAIL " + message + "\n").utf8))
    }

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

        // Plex Watchlist can supply a global Discover ID with no children even for an owned
        // series. Fetch with the active server's library ID instead.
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

        startSnapshotRestore()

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
            let item = Self.preservingConfirmedStreamFacts(
                in: redirected.item,
                from: state.value?.item
            )
            let taggedItem = tagged(item)
            nativeDetailItem = taggedItem
            artworkSourceIsReady = true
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

            let needsChildren: Bool
            switch item.kind {
            case .series, .season, .folder, .collection: needsChildren = true
            default: needsChildren = false
            }

            if needsChildren {
                publish(Detail(
                    item: taggedItem,
                    children: state.value?.children ?? [],
                    childrenLoaded: state.value?.childrenLoaded ?? false,
                    childrenLoadFailed: state.value?.childrenLoadFailed ?? false,
                    upcomingSchedule: state.value?.upcomingSchedule,
                    serverResumeEpisode: serverResumeEpisode
                ))
            } else {
                publish(Detail(
                    item: taggedItem,
                    children: [],
                    childrenLoaded: true,
                    upcomingSchedule: state.value?.upcomingSchedule
                ))
            }
            hasPaintedFreshDetail = true
            seedSources(from: taggedItem)
            async let trailer: Void = loadTrailers(
                for: item, provider: loadProvider, sourceGeneration: loadSourceGeneration
            )
            startStreamProbeEnrichment(
                for: item, provider: loadProvider, sourceGeneration: loadSourceGeneration
            )
            if !needsChildren { persistSnapshot() }
            startSpeculativeEnrichment(for: item)
            loadRelatedTitles(for: taggedItem)
            startedRelated = true

            let fetchedChildren: [MediaItem]
            if needsChildren {
                async let resumeTask: Bool = publishServerResumeEpisode(
                    for: item, provider: loadProvider,
                    sourceGeneration: loadSourceGeneration
                )
                let listing = await fetchChildren(loadProvider, of: item.id)
                guard !Task.isCancelled, isCurrent() else { return }
                fetchedChildren = listing?.items ?? []
                listEvidence.children = listing?.evidence ?? .unknown
                publish(Detail(
                    item: tagged(state.value?.item ?? taggedItem),
                    children: fetchedChildren.map(tagged),
                    childrenLoaded: true,
                    childrenLoadFailed: listing == nil,
                    upcomingSchedule: state.value?.upcomingSchedule,
                    serverResumeEpisode: serverResumeEpisode
                ))
                if prefetchesOpeningSeason,
                   let openingSeasonID = DetailOpeningSelection.openingSeasonID(
                    children: fetchedChildren,
                    resumeSeasonID: serverResumeEpisode?.seasonID
                ) {
                    openingSeasonPrefetchID = openingSeasonID
                    startOpeningSeasonPrefetch(openingSeasonID)
                }
                loadUpcomingSchedule(for: taggedItem)
                persistSnapshot()
                let resumeLoaded = await resumeTask
                guard !Task.isCancelled, isCurrent() else { return }
                finishedLoad = listing != nil && resumeLoaded
            } else {
                fetchedChildren = []
                finishedLoad = true
            }
            await finishDetailEnrichment(
                for: item, children: fetchedChildren,
                provider: loadProvider, sourceGeneration: loadSourceGeneration
            )
            await trailer
        } catch is CancellationError {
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


    @discardableResult
    private func resolveDiscoveryLibrarySource() async -> Bool {
        guard isDiscoveryItem, !Task.isCancelled, let seed = state.value?.item,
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
        resolvedTrailers = .loading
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
            async let status: Void = seed.requestTMDbID != nil ? refreshDiscoveryStatus() : ()
            async let trailer: Void = seed.providerID(.tmdb) != nil
                ? loadDiscoveryTrailer(for: seed, sourceGeneration: generation) : ()
            let adopted = await applyDiscoveryMetadata(
                await metadata.value, seed: seed, generation: generation
            )
            if !adopted {
                await trailer
                await status
                if sourceGeneration == generation, !Task.isCancelled,
                   seed.availability?.reportsLibraryCopy != true,
                   state.value?.item.availability?.reportsLibraryCopy == true {
                    return await resolveDiscoveryLibrarySource()
                }
            }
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
        persistSnapshot()

        async let status: Void = seed.requestTMDbID == nil ? refreshDiscoveryStatus() : ()
        let enriched = detail.item
        if enriched.kind == .series {
            loadUpcomingSchedule(for: enriched)
        }
        loadRelatedTitles(for: enriched)
        async let ratings = ratingsProvider.ratings(for: enrichedSeed)
        async let trailer: Void = seed.providerID(.tmdb) == nil
            ? loadDiscoveryTrailer(for: enriched, sourceGeneration: generation) : ()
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
        let candidates = orderedUnique(
            await onlineTrailerResolver(item)
                .compactMap(\.youTubeTrailerVideoID)
        )
        guard isCurrent(), discoveryTrailer == nil else { return }
        let workingID = await playableVideoIDResolver(candidates)
        guard isCurrent(), discoveryTrailer == nil else { return }
        if let workingID {
            surfaceTrailer(videoID: workingID, for: item)
            trailerCache.record(.working(workingID), for: item.id)
        } else {
            trailers = []
            trailerCache.record(.none, for: item.id)
        }
    }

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
        // Cast, ratings and other metadata can arrive while Seerr responds. Applying the
        // response to the pre-await item would discard those updates.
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

    public func refreshDiscoveryStatusNow(recheckLibrary: Bool = true) async {
        guard isDiscoveryItem else { return }
        let generation = sourceGeneration
        let alreadyAvailable = state.value?.item.availability?.reportsLibraryCopy == true
        await refreshDiscoveryStatus()
        guard sourceGeneration == generation, recheckLibrary || !alreadyAvailable,
              state.value?.item.availability?.reportsLibraryCopy == true,
              await resolveDiscoveryLibrarySource() else { return }
        await load()
    }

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
            }
        }
        let fetched = try await provider.item(id: loadItemID)
        guard !Task.isCancelled else { throw CancellationError() }
        return await redirectingSeasonToSeries(fetched, using: provider)
    }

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

    public func episodes(for seasonID: String) -> [MediaItem]? {
        seasonState(for: seasonID).episodes
    }

    public func upcomingEpisodes(for seasonIDs: [String]) -> [UpcomingEpisode] {
        var schedule = state.value?.upcomingSchedule?.upcomingEpisodes ?? []
        for id in seasonIDs {
            for preview in seasonState(for: id).catalogPreviews where !schedule.contains(where: {
                $0.seasonNumber == preview.seasonNumber && $0.episodeNumber == preview.episodeNumber
            }) {
                schedule.append(preview)
            }
        }
        return schedule
    }

    /// Snapshots can truncate a season, so automatic episode selection needs a live listing.
    public func liveEpisodes(for seasonID: String) -> [MediaItem]? {
        seasonState(for: seasonID).liveEpisodes
    }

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

    public func seasonLoadState(for seasonID: String) -> SeasonLoadState {
        seasonState(for: seasonID).loadState
    }

    public func seasonEpisodeRosterState(
        for seasonNumber: Int
    ) -> SeasonEpisodeRosterLoadState {
        seasonEpisodeRosters.state(for: seasonNumber)
    }

    private func startSpeculativeEnrichment(for item: MediaItem) {
        enrichmentItem = item
        enrichmentComplete = false
        enrichmentTask?.cancel()
        crossServerDiscoveryTask?.cancel()
        alternateSourceEnrichmentTask?.cancel()
        let taggedItem = tagged(item)
        enrichmentTask = Task(priority: .utility) { [weak self] in
            if Self.enrichmentDwellNanos > 0 {
                try? await Task.sleep(nanoseconds: Self.enrichmentDwellNanos)
                guard !Task.isCancelled else { return }
            }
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
            if item.id == rootID { playbackInventoryState.movieRelease = nil }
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

    private func finishDetailEnrichment(
        for item: MediaItem,
        children: [MediaItem],
        provider: any MediaProvider,
        sourceGeneration: UInt64
    ) async {
        async let ratingsDone: Void = enrichRatings(
            for: item,
            provider: provider,
            sourceGeneration: sourceGeneration
        )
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
        let metadata = detailMetadataTask
        await withTaskCancellationHandler {
            await metadata?.value
        } onCancel: {
            metadata?.cancel()
        }
        _ = await ratingsDone
        _ = await extrasDone
    }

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

    public func setActiveSeason(_ id: String) {
        if activeSeasonID != id { activeSeasonID = id }
        if hasSettledActiveSeason() { releaseDeferredExtrasIfReady() }
    }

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

    public func suspendEnrichment() {
        enrichmentSuspendedDuringLoad = true
        enrichmentTask?.cancel(); enrichmentTask = nil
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
            extrasDeferred = pendingExtrasContext != nil
        }
        seasonLoadingSuspended = true
        seriesSelection.cancelLoadTask()
        cancelSeasonLoads()
        seasonEpisodeRosters.reset()
    }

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

        if let local = provided.first(where: { !$0.isYouTubeTrailer }) {
            guard isStillLoaded(item, sourceGeneration: sourceGeneration) else { return }
            Self.trailerDiag("loadTrailers item=\(item.id) -> LOCAL trailer id=\(local.id)")
            trailers = [tagged(local.markingAsTrailer())]
            return
        }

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

        if let cached = trailerCache.outcome(for: item.id) {
            guard isStillLoaded(item, sourceGeneration: sourceGeneration) else { return }
            switch cached {
            case .working(let id): surfaceTrailer(videoID: id, for: item)
            case .none: trailers = []
            }
            return
        }

        if let optimistic = serverIDs.first {
            guard isStillLoaded(item, sourceGeneration: sourceGeneration) else { return }
            surfaceTrailer(videoID: optimistic, for: item)
        }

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
            trailers = []
            trailerCache.record(.none, for: item.id)
        }
    }

    private func isStillLoaded(_ item: MediaItem, sourceGeneration: UInt64) -> Bool {
        if self.sourceGeneration == sourceGeneration,
           case let .loaded(detail) = state,
           detail.item.id == item.id {
            return true
        }
        return false
    }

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

    private func orderedUnique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for id in ids where !id.isEmpty && !seen.contains(id) {
            seen.insert(id)
            out.append(id)
        }
        return out
    }

    private func stampTrailerContext(_ trailer: MediaItem, from item: MediaItem) -> MediaItem {
        guard trailer.isYouTubeTrailer else { return trailer }
        var copy = trailer
        if copy.parentTitle?.isEmpty != false { copy.parentTitle = item.title }
        if copy.productionYear == nil { copy.productionYear = item.productionYear }
        return copy
    }

    public func applyWatchedState(_ mutation: MediaItemMutation) {
        guard let mutation = mutation.allowed(by: activeProvider?.trackerWatchHistory) else { return }
        var matchingItem = state.value?.item
        if !sources.isEmpty { matchingItem?.sources = sources }
        let targetsDetail = matchingItem.map(mutation.targets) == true
        let changesWatchState = mutation.played != nil || mutation.resumePosition != nil
            || mutation.playedPercentage != nil || mutation.cascadesToSeasonEpisodes
        let reloadsWatchState = mutation.reloadsServerWatchState
        let pageItemID = state.value?.item.id
        let mayBelongToSeries = state.value?.item.kind == .series && mutation.item == nil
            && (mutation.kind == nil || mutation.kind == .episode || mutation.kind == .season)
        if changesWatchState || reloadsWatchState, targetsDetail || mayBelongToSeries
            || (pageItemID != nil && mutation.item?.seriesID == pageItemID)
            || state.value?.serverResumeEpisode.map(mutation.targets) == true
            || state.value?.children.contains(where: mutation.targets) == true
            || seasonStates.values.contains(where: { $0.episodes?.contains(where: mutation.targets) == true }) {
            watchChangeCount &+= 1
            seriesSelection.pendingSwitchTargetSE = nil
            if reloadsWatchState {
                detailWatchMutations.removeAll { mutation.replacesWatchState(of: $0.mutation) }
                seasonWatchMutations.removeAll { mutation.replacesWatchState(of: $0) }
                if !seasonLoadingSuspended {
                    Task { [weak self] in await self?.refreshAfterReturn() }
                }
            }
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

    public func reload() async {
        guard !isDiscoveryItem else { return }
        guard case .loaded = state else { await load(); return }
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

    public func refreshSeriesContextAfterReturn() async {
        guard state.value?.item.kind == .series else { return }
        await refreshAfterReturn()
    }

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
            // Provider errors can contain URLs with credentials. Log only the error
            // type.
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

    public func canSwitchToSource(accountID: String) -> Bool {
        guard accountID != activeSourceAccountID,
              sources.contains(where: { $0.accountID == accountID }),
              alternateProviderResolver(accountID) != nil else { return false }
        return true
    }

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

    public func switchToSource(accountID: String) async {
        guard accountID != activeSourceAccountID,
              let source = sources.first(where: { $0.accountID == accountID }),
              let provider = alternateProviderResolver(accountID) else { return }

        openingResolver = nil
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

        clearSeasonEpisodes()
        seasonWatchMutations = []
        activeSeasonID = nil
        preselectedSeasonID = nil

        let generation = sourceGeneration
        let previousLookup = trailerLoadGeneration
        await reload()
        if sourceGeneration == generation, trailerLoadGeneration == previousLookup {
            resolvedTrailers = .idle
        }
    }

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
                return result
            }
            return nil
        }
    }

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

    public func refreshRelatedLibraryScope() {
        guard let relatedTitlesItem else { return }
        relatedTitlesTask?.cancel()
        relatedTitlesTask = nil
        relatedTitlesLoader?.cancel()
        loadRelatedTitles(for: relatedTitlesItem)
    }

    private func loadRelatedTitles(for item: MediaItem) {
        guard let relatedTitlesLoader else { return }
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

    private func loadUpcomingSchedule(for item: MediaItem) {
        guard item.kind == .series else { return }
        let query = MetadataQuery(item).seriesScoped
        Task { [weak self] in
            guard let self else { return }
            if let cached = await SeriesScheduleResolver.shared.cachedRecord(for: query) {
                await MainActor.run { self.applyUpcomingSchedule(cached) }
            }
            let refreshed = await SeriesScheduleResolver.shared.refresh(query, tier: .foregroundFill)
            await MainActor.run { self.applyUpcomingSchedule(refreshed) }
        }
    }

    private func applyUpcomingSchedule(_ record: SeriesScheduleRecord) {
        guard var detail = state.value, detail.upcomingSchedule != record else { return }
        detail.upcomingSchedule = record
        publish(detail)
        persistSnapshot()
    }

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
                        state.catalogPreviews = listing?.upcoming ?? []
                        state.setEpisodes(self.preparedSeasonEpisodes(episodes))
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

    private func captureSeriesContext(from item: MediaItem) {
        guard item.kind == .series else {
            seriesEpisodeContext = nil
            return
        }
        seriesEpisodeContext = SeriesEpisodeContext(series: item)
    }

    private func applySnapshot(_ snapshot: DetailSnapshotCache.Snapshot) {
        listEvidence.children = .snapshot
        retainSourceRejections(snapshot.item.rejectedSourceIDs)
        let item = tagged(snapshot.item)
        captureSeriesContext(from: item)
        publish(Detail(
            item: item,
            children: snapshot.children.map(tagged),
            childrenLoaded: true,
            upcomingSchedule: snapshot.upcomingSchedule,
            serverResumeEpisode: serverResumeEpisode
        ))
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

    private func startSnapshotRestore() {
        snapshotRestoreTask?.cancel()
        let key = snapshotKey
        let cache = snapshotCache
        let generation = sourceGeneration
        let itemID = activeItemID
        let accountID = activeSourceAccountID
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
        // Older MediaBrowser snapshots can include virtual episodes among loose children.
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
        let restored = episodes.lazy
            .filter { !mediaBrowser || !$0.isMetadataOnlyEpisode }
            .prefix(Self.maxRestoredEpisodesPerSeason)
        state.setEpisodes(preparedSeasonEpisodes(Array(restored)))
        state.setFromSnapshot(true)
        reconcileSeriesSelection()
    }

    private func persistSnapshot() {
        guard let detail = state.value, !detail.item.id.isEmpty, !detail.childrenLoadFailed else { return }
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

    private func preparedSeasonEpisodes(_ episodes: [MediaItem]) -> [MediaItem] {
        let taggedEpisodes = episodes.map(tagged)
        let stamped = seriesEpisodeContext?.stamping(taggedEpisodes) ?? taggedEpisodes
        guard let history = activeProvider?.trackerWatchHistory, history.enabled else { return stamped }
        // Trakt requires an exact episode and parent identity pair, and the provider may
        // project episodes before parent IDs are available.
        let series = state.value?.item
        return stamped.map { episode in
            var item = episode
            if let series, series.kind == .series, item.kind == .episode,
               item.seriesID == nil || item.seriesID == series.id {
                item.providerIDs.mergeSeriesProviderIDs(from: series.providerIDs)
                if item.episodeOrdering == nil { item.episodeOrdering = series.episodeOrdering }
            }
            return history.project(item)
        }
    }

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

    private func seedSources(from primary: MediaItem) {
        guard initialSources.count > 1 else {
            if sources.count <= 1 {
                sources = []
            } else {
                sources = prunedToActiveAccounts(sources)
                    .map { stampedPrimarySource($0, from: primary) }
                applyUnifiedWatchState()
            }
            return
        }
        let activeSources = prunedToActiveAccounts(initialSources)
        guard activeSources.count > 1 else {
            sources = []
            return
        }
        sources = activeSources.map { source in
            guard source.itemID == primary.id,
                  source.accountID == activeSourceAccountID else { return source }
            var seeded = source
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

    private func startCrossServerDiscovery(for primary: MediaItem) {
        guard discoverySeed?.needsRequestLibraryVerification != true, let resolver = crossServerSourceResolver else { return }
        let token = enrichmentGeneration
        crossServerDiscoveryTask?.cancel()
        crossServerDiscoveryTask = Task(priority: .utility) { [weak self] in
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

    /// Sparse detail responses can omit the edition title. Carry it forward only for the same
    /// account and file to avoid mislabeling a replacement.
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
            result = discovered.map { stampedPrimarySource($0, from: primary) }
        } else {
            result = retained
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
        if result != sources || !resolution.rejectedSourceIDs.isEmpty {
            sources = result
            applyUnifiedWatchState()
            persistSnapshot()
        }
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

    private struct AlternateSourceEnrichmentResult: Sendable {
        var updates: [AlternateSourceUpdate]
        var unreachableAccountIDs: Set<String>
    }

    private nonisolated static func fetchAlternateSourceUpdates(
        _ requests: [AlternateSourceRequest],
        maxConcurrent: Int
    ) async -> AlternateSourceEnrichmentResult {
        guard !requests.isEmpty else {
            return AlternateSourceEnrichmentResult(updates: [], unreachableAccountIDs: [])
        }
        let concurrency = max(1, min(maxConcurrent, requests.count))
        return await withTaskGroup(of: (Int, AlternateSourceUpdate?, Bool).self) { group in
            var nextIndex = 0
            func makeTask(index: Int, request: AlternateSourceRequest) {
                group.addTask {
                    let alt: MediaItem
                    do {
                        alt = try await request.provider.item(id: request.itemID)
                    } catch {
                        return (index, nil, error as? AppError == .serverUnreachable)
                    }
                    guard alt.id == request.itemID,
                          alt.sourceAccountID == nil || alt.sourceAccountID == request.accountID else {
                        return (index, nil, false)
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
                    ), false)
                }
            }
            for _ in 0..<concurrency {
                let index = nextIndex
                nextIndex += 1
                makeTask(index: index, request: requests[index])
            }

            var byIndex: [Int: AlternateSourceUpdate] = [:]
            var unreachable: Set<String> = []
            while let (index, update, isUnreachable) = await group.next() {
                if let update {
                    byIndex[index] = update
                } else if isUnreachable {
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

    private func applyAlternateSourceUpdates(
        _ updates: [AlternateSourceUpdate],
        unreachableAccountIDs: Set<String>,
        primaryID: String
    ) {
        guard case let .loaded(detail) = state, detail.item.id == primaryID else { return }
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

    public func playButtonTitle(for item: MediaItem) -> LocalizedStringResource {
        item.playActionTitle
    }
}

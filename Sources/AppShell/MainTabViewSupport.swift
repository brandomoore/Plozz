#if canImport(SwiftUI)
import SwiftUI
import AppRuntime
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHome
import FeatureHomeCore
import FeatureMusic
import FeaturePlayback
import MediaTransportCore
import MetadataKit
import FeatureSearch
import FeatureSettings
import FeatureProfiles
import RatingsService
import TraktService
import SeerService
import SimklService
import AniListService
import MALService
import LastFmService

/// Only an untagged item may fall back to the primary account. A missing explicit source must never
/// redirect to another server.
func resolveProvider(_ accountID: String?, in accounts: [ResolvedAccount]) throws -> any MediaProvider {
    let account: ResolvedAccount?
    if let accountID {
        account = accounts.first { $0.account.id == accountID }
    } else {
        account = accounts.first
    }
    guard let account else {
        PlozzLog.app.error("Media source is no longer available for this route")
        throw AppError.unauthorized
    }
    return account.provider
}

func resolveOptionalProvider(_ accountID: String, in accounts: [ResolvedAccount]) -> (any MediaProvider)? {
    accounts.first(where: { $0.account.id == accountID })?.provider
}

func makeHeroFeaturedProvider(
    seer: SeerService,
    accounts: [ResolvedAccount],
    hideWatched: Bool,
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef]
) -> FeaturedContentProviding {
    let fetchWatchState = makeHeroWatchStateFetcher(accounts: accounts)
    return { limit in
        let candidateLimit = HeroCandidatePool.requestLimit(
            finalLimit: limit,
            hideWatched: hideWatched
        )
        let items: [MediaItem]
        do {
            items = try await seer.trending(limit: candidateLimit)
        } catch is CancellationError {
            return []
        } catch {
            PlozzLog.networking.error("Hero Featured candidates could not be loaded")
            return []
        }
        return await HeroCandidateWatchStateEnricher.enrich(
            items,
            enabled: hideWatched,
            sourceRefs: identitySources,
            fetch: fetchWatchState
        )
    }
}

func makeHeroFeaturedStatusProvider(
    seer: SeerService
) -> HeroFeaturedStatusProviding {
    { items in
        await seer.availabilityUpdates(for: items)
    }
}

func makeHeroDiscoveryProvider(
    accounts: [ResolvedAccount],
    hideWatched: Bool,
    visibility: HomeLibraryVisibilityModel,
    heroSettings: HeroSettingsModel,
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef]
) -> HeroDiscoveryContentProviding {
    let runtime = HeroDiscoveryRuntime(
        accounts: accounts, identitySources: identitySources,
        allowsDiscovery: { await heroSettings.allowsDiscovery }
    )
    return { request, sources in
        let currentVisibility = await visibility.visibility
        return await runtime.candidates(
            request, sources: sources, hideWatched: hideWatched,
            visibility: currentVisibility
        )
    }
}

func seerRequestResult(_ outcome: SeerRequestOutcome, actingName: String?) -> MediaRequestActionResult {
    switch outcome {
    case let .successElsewhere(message):
        return .init(confirmation: message)
    case let .success(status):
        return .success(status)
    case let .failure(reason):
        let who = actingName ?? "This account"
        switch reason {
        case .mediaServer:
            return .failure(title: "Request Failed", message: .copy(reason.userMessage))
        case .cancelled:
            return .init()
        case .signInRequired:
            return .failure(title: "Sign in again", message: .copy(reason.userMessage))
        case .unavailableSelection, .preferenceSaveFailed:
            return .failure(title: "Request unavailable", message: .copy(reason.userMessage))
        case .noDefaults:
            return .failure(
                title: "No Default Server",
                message: .copy("\(actingName ?? "Your Seerr user") has no default quality profile or server set. Set one in the Seerr web app, then try again.")
            )
        case .noPermission:
            return .failure(
                title: "Not Allowed",
                message: .copy("\(who) doesn’t have permission to request this. Check the user’s permissions in Seerr.")
            )
        case .quotaExceeded:
            return .failure(
                title: "Request Limit Reached",
                message: .copy("\(who) has reached the request limit. Try again later or adjust the quota in Seerr.")
            )
        case .alreadyRequested:
            return .failure(
                title: "Already Requested",
                message: .copy("This title has already been requested.")
            )
        case .invalidActingUser:
            return .failure(
                title: "Seerr User Not Found",
                message: .copy("The linked Seerr user no longer exists. Re-link this profile in Settings ▸ Everyone ▸ Seerr.")
            )
        case .mappingNeedsRelink:
            return .failure(
                title: "Relink Seerr User",
                message: .copy(reason.userMessage)
            )
        case .unreachable:
            return .failure(
                title: "Can’t Reach Seerr",
                message: .copy("Couldn’t reach the Seerr server. Check your connection and try again.")
            )
        case let .unknown(message):
            return .failure(title: "Request Failed", message: message.map { .serverText($0) })
        }
    }
}

func makeHeroRandomProvider(
    accounts: [ResolvedAccount],
    hideWatched: Bool,
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef]
) -> RandomLibraryContentProviding {
    let providersByAccount = Dictionary(
        accounts.map { ($0.account.id, $0.provider) },
        uniquingKeysWith: { first, _ in first }
    )
    let fetchWatchState = makeHeroWatchStateFetcher(accounts: accounts)
    return { libraries, limit in
        let candidateLimit = HeroCandidatePool.requestLimit(
            finalLimit: limit,
            hideWatched: hideWatched
        )
        let items = await HeroRandomLibraryLoader.load(libraries: libraries, limit: candidateLimit) { library, requestLimit in
            guard let provider = providersByAccount[library.accountID] else { return [] }
            let page = PageRequest(
                startIndex: 0,
                limit: requestLimit,
                sort: SortDescriptor(field: .random, direction: .descending)
            )
            guard let result = try? await provider.items(
                in: library.libraryID,
                kind: library.kind,
                page: page
            ) else {
                return []
            }
            return result.items.map {
                $0.taggingSource(library.accountID).taggingLibrary(library.libraryID)
            }
        }
        return await HeroCandidateWatchStateEnricher.enrich(
            items,
            enabled: hideWatched,
            sourceRefs: { item in
                identitySources(item).filter {
                    $0.accountID != item.sourceAccountID || $0.itemID != item.id
                }
            },
            fetch: fetchWatchState
        )
    }
}

private func makeHeroWatchStateFetcher(
    accounts: [ResolvedAccount]
) -> @Sendable (MediaSourceRef) async -> MediaItem? {
    let providersByAccount = Dictionary(
        accounts.map { ($0.account.id, $0.provider) },
        uniquingKeysWith: { first, _ in first }
    )
    return { source in
        guard let provider = providersByAccount[source.accountID],
              let item = try? await provider.item(id: source.itemID)
        else {
            return nil
        }
        return item.taggingSource(source.accountID)
    }
}

/// Discovery cards may use only live-verified copies, not additional matches from the identity
/// index.
func makeHeroWatchStateRefresher(
    accounts: [ResolvedAccount],
    hideWatched: Bool,
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef]
) -> @Sendable ([MediaItem]) async -> [MediaItem] {
    let fetchWatchState = makeHeroWatchStateFetcher(accounts: accounts)
    return { items in
        await HeroCandidateWatchStateEnricher.enrich(
            items,
            enabled: hideWatched,
            sourceRefs: identitySources,
            fetch: fetchWatchState
        )
    }
}

func makeHeroMetadataEnricher(
    accounts: [ResolvedAccount],
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
    ratingsProvider: any ExternalRatingsProviding = DisabledRatingsProvider(),
    seer: SeerService? = nil,
    hideWatched: Bool = false,
    visibility: @escaping @Sendable () async -> HomeLibraryVisibility = { .default },
    allowsDiscovery: @escaping @Sendable () async -> Bool = { true }
) -> @Sendable ([MediaItem]) async -> [MediaItem] {
    let enricher = HeroMetadataEnricher(
        accounts: accounts,
        targetSelector: {
            bestSourcePlayItem(
                $0,
                accounts: accounts,
                identitySources: identitySources
            )
        },
        ratingsProvider: ratingsProvider,
        requestIdentityResolver: { item in
            guard await seer?.hasRequestDestination == true else { return nil }
            return await ExternalTitleMetadataResolver.shared.tmdbID(for: item)
        },
        libraryTargetResolver: heroLibraryTargetResolver(
            in: accounts, identitySources: identitySources,
            visibility: visibility, allowsDiscovery: allowsDiscovery
        ),
        hideWatched: hideWatched
    )
    return { await enricher.enrich($0) }
}

/// Return no account ID for a merged grid or the browse model will overwrite each item's source
/// with one server.
func resolveLibraryBrowse(
    for library: MediaLibrary,
    in accounts: [ResolvedAccount],
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
    identityRevision: @escaping @Sendable () -> Int = { 0 }
) throws -> (provider: any MediaProvider, sourceAccountID: String?) {
    let accountIDs = library.allSourceAccountIDs
    if accountIDs.count > 1 {
        let sources: [AggregatedLibrarySource] = accountIDs.compactMap { accountID in
            guard
                let provider = resolveOptionalProvider(accountID, in: accounts),
                let containerID = library.containerID(forSourceAccountID: accountID)
            else { return nil }
            return AggregatedLibrarySource(accountID: accountID, containerID: containerID, provider: provider)
        }
        if sources.count > 1 {
            return (
                AggregatedLibraryProvider(
                    sources: sources,
                    serverInfo: accounts.sourceServerInfo(),
                    identitySources: identitySources,
                    identityRevision: identityRevision
                ),
                nil
            )
        }
        if let only = sources.first {
            return (only.provider, only.accountID)
        }
        PlozzLog.app.error("No active source remains for the requested library")
        throw AppError.unauthorized
    }
    return (try resolveProvider(library.sourceAccountID, in: accounts), library.sourceAccountID)
}

func librarySourceSignature(_ library: MediaLibrary) -> String {
    let sources = library.allSourceAccountIDs
        .map { "\($0)/\(library.containerID(forSourceAccountID: $0) ?? "")" }
        .sorted()
        .joined(separator: ",")
    return "\(library.kind.rawValue)|\(sources)"
}

/// Direct play bypasses detail. Recheck live locality because Plex advertises LAN addresses even to
/// remote clients; an episode's resume belongs to its actual copy.
func bestSourcePlayItem(
    _ item: MediaItem,
    accounts: [ResolvedAccount],
    identitySources: (MediaItem) -> [MediaSourceRef]
) -> MediaItem {
    PlaybackSourceSelection.bestPlayItem(
        item,
        accounts: accounts,
        identitySources: identitySources
    )
}

/// Exclude attempted servers even after an explicit pick fails, but reconcile resume across all
/// live copies so switching servers cannot rewind.
private func failoverPlayItem(
    _ item: MediaItem,
    accounts: [ResolvedAccount],
    identitySources: (MediaItem) -> [MediaSourceRef],
    tried: Set<String>
) -> MediaItem? {
    let activeAccountIDs = Set(accounts.map(\.account.id))
    let liveLocality: [String: SourceLocality] = Dictionary(
        accounts.map { ($0.account.id, $0.provider.connectionLocality) },
        uniquingKeysWith: { first, _ in first }
    )
    func withLiveLocality(_ source: MediaSourceRef) -> MediaSourceRef {
        guard let locality = liveLocality[source.accountID] else { return source }
        var copy = source
        copy.locality = locality
        return copy
    }

    var unioned = item.sources
    var seen = Set(unioned.map(\.id))
    for ref in identitySources(item) where seen.insert(ref.id).inserted {
        unioned.append(ref)
    }

    let liveSources = (activeAccountIDs.isEmpty
        ? unioned
        : unioned.filter { activeAccountIDs.contains($0.accountID) })
        .map(withLiveLocality)

    guard let selection = CrossSourceSelector.bestSelection(
        from: liveSources,
        capabilities: .detected(),
        preferring: nil,
        excluding: tried
    ) else {
        return nil
    }

    return MediaItem.retargetedForPlayback(
        item: item,
        sources: liveSources,
        activeAccountID: selection.source.accountID,
        versionID: selection.version?.id
    )
}

@MainActor
private func makePlayerViewModel(
    for request: PlayRequest,
    accounts: [ResolvedAccount],
    metadataLanguage: @escaping @MainActor @Sendable () -> String,
    networkFileResolver: any MediaTransportNetworkFileResolving,
    authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
    offlinePlaybackResolver: (any OfflinePlaybackResolving)? = nil,
    behavior: SubtitleBehavior,
    style: SubtitleStyle,
    playbackSettings: PlaybackSettings,
    playbackPreferences: PlaybackPreferencesStore,
    spoilerSettings: SpoilerSettings,
    subtitlePolicy: SubtitlePolicy,
    audioPolicy: AudioPolicy,
    seriesTrackStore: any SeriesTrackPreferenceStoring,
    subtitleProfileID: String,
    scrobbler: any TraktScrobbling,
    watchBridge: WatchOutboxBridge,
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
    onSubtitleStyleChanged: @escaping (SubtitleStyle) -> Void = { _ in },
    adoptedResolved: PlayerViewModel.PrefetchedPlayback? = nil,
    continuation: PlaybackContinuation? = nil,
    versionPreferences: any VersionPreferenceStoring = VersionPreferenceStore()
) throws -> PlayerViewModel {
    guard !request.item.isYouTubeTrailer else {
        PlozzLog.playback.error("External YouTube trailer was incorrectly routed to the built-in player.")
        throw AppError.invalidResponse
    }
    // Convergence may run off-main. Read the latest identity snapshot on the main actor
    // together with validation of the launching profile.
    let convergingItem = request.item
    let primaryAccountID = accounts.first?.account.id
    // The live guard must use the same origin as the mutation factory, including its
    // primary-account fallback, or a drain can disturb the streaming session.
    let liveAccountID = request.item.sourceAccountID ?? primaryAccountID
    let liveItemID = request.item.id
    let episodeProvider = try resolveProvider(request.item.sourceAccountID, in: accounts)
    let neighborResolver: (@Sendable () async -> (previous: MediaItem?, next: MediaItem?))?
    if convergingItem.kind == .episode, convergingItem.seasonID != nil {
        // Resolve the remembered version against each neighbor's files. A show's preferred
        // format carries across episodes; file IDs do not.
        let deviceCapabilities = MediaCapabilities.detected()
        neighborResolver = {
            guard let (previous, next) = try? await EpisodeSequence.playbackNeighbors(
                of: convergingItem, from: episodeProvider
            ) else { return (nil, nil) }
            func applyingPreferredVersion(_ episode: MediaItem?) -> MediaItem? {
                guard let episode, episode.versions.count > 1 else { return episode }
                let id = DetailPlaybackSelection.preferredVersionID(
                    for: episode,
                    versions: episode.versions,
                    versionOverride: nil,
                    preferences: versionPreferences,
                    capabilities: deviceCapabilities
                )
                guard let id else { return episode }
                return episode.selectingVersion(id)
            }
            return (applyingPreferredVersion(previous), applyingPreferredVersion(next))
        }
    } else {
        neighborResolver = nil
    }
    // Simkl needs show IDs even when the provider supplies only episode IDs.
    let seriesIDResolver: (@Sendable () async -> [String: String]?)?
    if convergingItem.kind == .episode, let seriesID = convergingItem.seriesID {
        seriesIDResolver = {
            (try? await episodeProvider.item(id: seriesID))?.providerIDs
        }
    } else {
        seriesIDResolver = nil
    }
    let episodeViewModel = PlayerViewModel(
        provider: episodeProvider,
        itemID: request.item.id,
        mediaSourceID: request.item.selectedVersionID,
        episodeItem: request.item,
        continuation: continuation,
        offlinePlaybackResolver: offlinePlaybackResolver,
        behavior: behavior,
        style: style,
        subtitlePolicy: subtitlePolicy,
        audioPolicy: audioPolicy,
        playbackSettings: playbackSettings,
        spoilerSettings: spoilerSettings,
        seriesTrackStore: seriesTrackStore,
        seriesAccountFallbackID: primaryAccountID,
        subtitleProfileID: subtitleProfileID,
        startPosition: request.startPosition,
        scrobbler: scrobbler,
        engineFactory: HybridPlayback.engineFactory(
            networkFileResolver: networkFileResolver,
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            playbackPreferences: playbackPreferences
        ),
        authenticatedHTTPResolver: authenticatedHTTPResolver,
        neighborResolver: neighborResolver,
        playlistContext: request.playlist,
        seriesIDResolver: seriesIDResolver,
        onPlaybackStopped: makePlaybackStoppedHandler(
            convergingItem: convergingItem,
            primaryAccountID: primaryAccountID,
            liveAccountID: liveAccountID,
            liveItemID: liveItemID,
            watchBridge: watchBridge,
            identitySources: identitySources
        ),
        onPlaybackStoppedWithoutProgress: {
            Task { @MainActor in
                watchBridge.endWithoutProgress(liveAccountID, liveItemID, convergingItem.kind)
            }
        },
        onPlaybackStarted: { resolved in
            if let liveAccountID {
                Task { @MainActor in
                    watchBridge.beginLiveSession(liveAccountID, resolved.taggingSource(liveAccountID))
                }
            }
        },
        onPlaybackCheckpoint: makePlaybackCheckpointHandler(
            convergingItem: convergingItem,
            primaryAccountID: primaryAccountID,
            watchBridge: watchBridge,
            identitySources: identitySources
        ),
        onTrackerPlayback: { sample in
            Task { @MainActor in watchBridge.trackerPlayback(sample) }
        },
        adoptedResolved: adoptedResolved
    )
    episodeViewModel.enableOnDemandDisplayTransitions()
    episodeViewModel.onSubtitleStyleChanged = onSubtitleStyleChanged
    episodeViewModel.controls.infoCard.castDetailLoader = makeCastDetailLoader(
        for: request.item,
        accounts: accounts,
        metadataLanguage: metadataLanguage,
        // A series cast list can omit guest roles. Missing person credits do not prove the
        // viewer lacks the show.
        librarySources: identitySources
    )
    return episodeViewModel
}


/// Checkpoints update other servers without ending the live session or changing the visible card.
/// The streaming server remains deferred until stop.
func makePlaybackCheckpointHandler(
    convergingItem: MediaItem,
    primaryAccountID: String?,
    watchBridge: WatchOutboxBridge,
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef]
) -> @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void {
    { position, percent in
        let capturedAt = Date()
        Task { @MainActor in
            let union = watchBridge.identitySources?(convergingItem) ?? identitySources(convergingItem)
            let mutation = WatchMutationFactory.playbackStop(
                item: convergingItem,
                position: position,
                watchedPercent: percent,
                primaryAccountID: primaryAccountID,
                additionalSources: union,
                crossServerSync: watchBridge.crossServerSync(),
                capturedAt: capturedAt
            )
            guard let mutation else { return }
            FanoutDiagnostics.emit(FanoutDiagnostics.stopLine(
                title: convergingItem.title,
                kind: convergingItem.kind,
                itemID: convergingItem.id,
                originAccountID: convergingItem.sourceAccountID ?? primaryAccountID,
                identities: MediaItemIdentity.identities(for: convergingItem),
                indexUnion: union,
                mutationTargets: mutation.targets,
                played: mutation.played,
                resumePosition: mutation.resumePosition,
                watchedPercent: percent,
                phase: "checkpoint"
            ))
            watchBridge.checkpoint(mutation)
        }
    }
}

func makePlaybackStoppedHandler(
    convergingItem: MediaItem,
    primaryAccountID: String?,
    liveAccountID: String?,
    liveItemID: String,
    watchBridge: WatchOutboxBridge,
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef]
) -> @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void {
    { position, percent in
        let capturedAt = Date()
        Task { @MainActor in
            let union = watchBridge.identitySources?(convergingItem) ?? identitySources(convergingItem)
            let mutation = WatchMutationFactory.playbackStop(
                item: convergingItem,
                position: position,
                watchedPercent: percent,
                primaryAccountID: primaryAccountID,
                additionalSources: union,
                crossServerSync: watchBridge.crossServerSync(),
                capturedAt: capturedAt
            )
            FanoutDiagnostics.emit(FanoutDiagnostics.stopLine(
                title: convergingItem.title,
                kind: convergingItem.kind,
                itemID: convergingItem.id,
                originAccountID: convergingItem.sourceAccountID ?? primaryAccountID,
                identities: MediaItemIdentity.identities(for: convergingItem),
                indexUnion: union,
                mutationTargets: mutation?.targets,
                played: mutation?.played,
                resumePosition: mutation?.resumePosition,
                watchedPercent: percent
            ))
            watchBridge.finishPlayback(liveAccountID, liveItemID, percent, mutation, convergingItem)
        }
    }
}




extension View {
    func playerHost(
        playRequest: Binding<PlayRequest?>,
        resumePrompt: Binding<PlaybackResumeIntent?>,
        pendingPlaylistOrigin: Binding<VideoPlaylistPlaybackOrigin?>,
        accounts: [ResolvedAccount],
        metadataLanguage: @escaping @MainActor @Sendable () -> String,
        networkFileResolver: any MediaTransportNetworkFileResolving,
        authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
        offlinePlaybackResolver: (any OfflinePlaybackResolving)?,
        behavior: SubtitleBehavior,
        style: SubtitleStyle,
        playbackSettingsModel: PlaybackSettingsModel,
        circadian: NightShiftSettingsModel,
        playbackPreferences: PlaybackPreferencesStore,
        spoilerSettings: SpoilerSettings,
        subtitlePolicy: SubtitlePolicy,
        audioPolicy: AudioPolicy,
        seriesTrackStore: any SeriesTrackPreferenceStoring,
        subtitleProfileID: String,
        sonosNamespace: String? = nil,
        isKids: Bool,
        disabledLibraryKeys: Set<String>,
        versionPreferences: any VersionPreferenceStoring,
        scrobbler: any TraktScrobbling,
        watchBridge: WatchOutboxBridge,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        showDiagnostics: Bool,
        themePalette: ThemePalette,
        onSubtitleStyleChanged: @escaping (SubtitleStyle) -> Void,
        onOpenPerson: @escaping (MediaPerson, String?) -> Void,
        onOpenTitle: @escaping (MediaItem) -> Void,
        seer: SeerService,
        cinemaActions: @escaping CinemaPreviewSession.Actions,
        continueWatching: @escaping @MainActor () -> [MediaItem] = { [] }
    ) -> some View {
        playbackPresentation(playRequest: playRequest, resumePrompt: resumePrompt, onResume: { intent, startPosition in
            let item = intent.item
            let origin = pendingPlaylistOrigin.wrappedValue
                .flatMap { $0.containsSelection(item) ? $0 : nil }
            let playlist: VideoPlaylistPlaybackContext? = origin.flatMap { origin in
                guard let provider = try? resolveProvider(origin.accountID, in: accounts) else { return nil }
                return VideoPlaylistPlaybackContext(origin: origin, provider: provider)
            }
            pendingPlaylistOrigin.wrappedValue = nil
            guard let request = intent.request(at: startPosition, playlist: playlist) else { return }
            HandoffDiagnostics.emit(
                "tap RESUME_CHOICE trace=\(request.traceID.uuidString.prefix(8)) "
                    + "item=\(item.id) start=\(Int(startPosition))"
            )
            resumePrompt.wrappedValue = nil
            playRequest.wrappedValue = request
        }) { request in
            PlayerPresentation(
                request: request,
                playPreviews: { session, prepared, isCurrent in
                    let settings = playbackSettingsModel.settings
                    guard settings.cinemaPreviews.isEnabled else { return }
                    try await session.playIfNeeded(
                        before: prepared.item, startPosition: prepared.startPosition,
                        accounts: accounts, profileID: subtitleProfileID, isKids: isKids,
                        disabledLibraryKeys: disabledLibraryKeys, settings: settings,
                        offlineResolver: offlinePlaybackResolver, behavior: behavior, style: style,
                        subtitlePolicy: subtitlePolicy, audioPolicy: audioPolicy, preferences: playbackPreferences,
                        factory: HybridPlayback.engineFactory(
                            networkFileResolver: networkFileResolver, authenticatedHTTPResolver: authenticatedHTTPResolver,
                            playbackPreferences: playbackPreferences
                        ),
                        resolver: authenticatedHTTPResolver, streamingOptions: { _ in nil },
                        isCurrent: { isCurrent() && playRequest.wrappedValue?.traceID == request.traceID },
                        actions: cinemaActions
                    )
                },
                make: { request, adopted, continuation in
                    let model = try makePlayerViewModel(
                        for: request,
                        accounts: accounts,
                        metadataLanguage: metadataLanguage,
                        networkFileResolver: networkFileResolver,
                        authenticatedHTTPResolver: authenticatedHTTPResolver,
                        offlinePlaybackResolver: offlinePlaybackResolver,
                        behavior: behavior,
                        style: style,
                        playbackSettings: playbackSettingsModel.settings,
                        playbackPreferences: playbackPreferences,
                        spoilerSettings: spoilerSettings,
                        subtitlePolicy: subtitlePolicy,
                        audioPolicy: audioPolicy,
                        seriesTrackStore: seriesTrackStore,
                        subtitleProfileID: subtitleProfileID,
                        scrobbler: scrobbler,
                        watchBridge: watchBridge,
                        identitySources: identitySources,
                        onSubtitleStyleChanged: onSubtitleStyleChanged,
                        adoptedResolved: adopted,
                        continuation: continuation,
                        versionPreferences: versionPreferences
                    )
                    model.controls.videoZoom.bindAutoCropFraming(to: playbackSettingsModel, platform: .current)
                    model.controls.circadian = circadian
                    model.controls.infoCard.openPersonPage = { person in
                        onOpenPerson(person, request.item.sourceAccountID)
                    }
                    model.controls.infoCard.openTitlePage = onOpenTitle
                    model.continueWatchingSnapshot = continueWatching
                    return model
                },
                makeFailover: { failedItem, tried in
                    failoverPlayItem(
                        failedItem,
                        accounts: accounts,
                        identitySources: identitySources,
                        tried: tried
                    )
                },
                showDiagnostics: showDiagnostics,
                themePalette: themePalette,
                versionPreferences: versionPreferences,
                prepareVersion: { choice, item in
                    guard let account = item.sourceAccountID
                        .flatMap({ id in accounts.first { $0.account.id == id } })
                        ?? (item.sourceAccountID == nil ? accounts.first : nil) else {
                        throw AppError.unauthorized
                    }
                    return try await choice.prepare(
                        item, provider: account.provider, settings: playbackSettingsModel,
                        preferences: versionPreferences, offlineResolver: offlinePlaybackResolver,
                        sourceResolver: crossServerSourceResolver(in: accounts, identitySources: identitySources),
                        isCurrent: { playRequest.wrappedValue?.traceID == request.traceID }
                    )
                },
                versionAuthorizationScope: [subtitleProfileID, String(isKids)] + disabledLibraryKeys.sorted() + accounts.flatMap {
                    [$0.account.id, $0.provider.session.userID, $0.plexHomeUserID ?? "",
                     $0.credentialRevision.rawValue.uuidString]
                },
                playbackSettings: playbackSettingsModel.settings,
                sonosNamespace: sonosNamespace,
                isKids: isKids
            )
            .seerRequestDestination(seer)
        }
    }
}

#endif

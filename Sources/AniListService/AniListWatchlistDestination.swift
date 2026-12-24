import CoreModels
import CoreNetworking
import Foundation

/// Reads AniList's Planning list and applies local watchlist changes only
/// to absent or planning entries; playback and history have separate rules.
///
/// Anime-only by construction rather than by a special case: ``resolve(_:)``
/// answers `nil` unless the title carries an AniList or MyAnimeList id, and the
/// reconciler already treats an unresolvable target as "this destination has
/// nothing to say about this title". So watchlisting Dune never touches AniList,
/// and watchlisting Frieren does — without anywhere in the app having to hold an
/// opinion about what counts as anime.
///
/// That only became possible once ``WatchlistExternalID`` learned the anime
/// namespaces. The identity layer had carried AniList/MAL/AniDB ids all along;
/// the watchlist target was dropping them on the way through, which is why this
/// destination could not previously be written at all.
public actor AniListWatchlistDestination:
    WatchlistDestination, WatchlistReconciliationScopedApplying {
    public nonisolated let id: WatchlistDestinationID
    public nonisolated var reconciliationScope: String {
        let identity = tokenStore.load().map {
            WatchlistReconciliationIdentity.credential($0.accessToken)
        } ?? "disconnected"
        return id.rawValue + "#" + identity
    }
    /// No IMDb/TMDb/TVDb: AniList cannot look a title up by them, and offering an
    /// identity it cannot use would only mint bindings that resolve to nothing.
    ///
    /// AniDB **is** accepted even though AniList's API has no AniDB lookup,
    /// because ``AnimeIDMapper`` translates it — and that matters more than it
    /// sounds. Jellyfin and Plex anime libraries (Shoko especially) usually tag
    /// only AniDB, so without this the destination would decline nearly every
    /// anime the viewer actually owns while appearing to work.
    public nonisolated let capabilities = WatchlistDestinationCapabilities(
        readable: true,
        writable: true,
        removable: true,
        bindingRequirement: .globalExternalIdentity,
        globalIdentityNamespaces: [.aniList, .myAnimeList, .aniDB]
    )

    private let client: AniListClient
    private let tokenStore: AniListTokenStoring
    private let activation: TrackerActivationStore
    /// The viewer's AniList user id, needed to read or delete a list entry.
    /// Resolved once and kept: it cannot change without the token changing too.
    private var cachedUserID: Int?
    private var cachedUserCredentialIdentity: String?

    public init(
        config: AniListConfig,
        http: HTTPClient,
        tokenStore: AniListTokenStoring
    ) {
        self.init(config: config, http: http, tokenStore: tokenStore, activation: .init("anilist"))
    }

    init(config: AniListConfig, http: HTTPClient, tokenStore: AniListTokenStoring, activation: TrackerActivationStore) {
        id = WatchlistDestinationID(rawValue: "anilist")!
        client = AniListClient(config: config, http: http)
        self.tokenStore = tokenStore
        self.activation = activation
    }

    public func fetchEntries() async throws -> [WatchlistDestinationEntry] {
        let generation = activation.profileGeneration
        let token = try accessToken()
        let userID = try await userID(accessToken: token)
        guard generation == activation.profileGeneration, try accessToken() == token else {
            throw WatchlistDestinationError.authenticationRequired
        }
        let entries = try await client.planningEntries(
            userID: userID,
            accessToken: token
        )
        guard generation == activation.profileGeneration, try accessToken() == token else {
            throw WatchlistDestinationError.authenticationRequired
        }
        return try entries.map { try entry(from: $0) }
    }

    public func resolve(
        _ target: WatchlistMutationTarget
    ) async throws -> WatchlistDestinationBinding? {
        // Series only. AniList lists anime films too, but they are catalogued as
        // their own works and a film in the viewer's library rarely carries an
        // AniList id — so a movie reaching here is far more likely to be a
        // mismatch than a genuine anime film.
        guard target.kind == .series else { return nil }
        guard let external = target.externalIDs.first(where: {
            capabilities.globalIdentityNamespaces.contains($0.namespace)
        }) else { return nil }
        return WatchlistDestinationBinding(
            destinationID: id,
            opaqueValue: "\(target.kind.rawValue)|\(external.namespace.rawValue)|\(external.value)"
        )
    }

    public func apply(
        _ desiredState: WatchlistDesiredState,
        to binding: WatchlistDestinationBinding
    ) async throws {
        try await apply(
            desiredState,
            to: binding,
            expectedReconciliationScope: reconciliationScope
        )
    }

    public func apply(
        _ desiredState: WatchlistDesiredState,
        to binding: WatchlistDestinationBinding,
        expectedReconciliationScope: String
    ) async throws {
        _ = try await applyReportingMembership(desiredState, to: binding, expectedReconciliationScope: expectedReconciliationScope)
    }

    public func applyReportingMembership(
        _ desiredState: WatchlistDesiredState, to binding: WatchlistDestinationBinding,
        expectedReconciliationScope: String
    ) async throws -> WatchlistApplyOutcome {
        guard binding.destinationID == id,
              let parsed = Self.parse(binding.opaqueValue) else {
            throw WatchlistDestinationError.permanent
        }
        guard reconciliationScope == expectedReconciliationScope else {
            throw WatchlistDestinationError.authenticationRequired
        }
        let generation = activation.profileGeneration
        guard let tokens = tokenStore.load(), reconciliationScope == expectedReconciliationScope else {
            throw WatchlistDestinationError.authenticationRequired
        }
        let validate: @Sendable () throws -> Void = { [self] in
            try Task.checkCancellation()
            guard activation.profileGeneration == generation, tokenStore.load() == tokens,
                  reconciliationScope == expectedReconciliationScope else {
                throw WatchlistDestinationError.authenticationRequired
            }
        }
        do {
            try validate()
            let ids = try await Self.mediaIDs(for: parsed.externalID)
            return try await AniListClient.mutationGate.runUnlessCancelled { [client] in
                let result = try await client.listTarget(
                    mediaID: ids.anilist, malID: ids.mal, kind: nil,
                    accessToken: tokens.accessToken, validateScope: validate
                )
                guard let media = result.Media else { throw WatchlistDestinationError.permanent }
                try validate()
                if let entry = media.mediaListEntry {
                    let status = try entry.observation().mutationListProgress().status
                    if status != .planning, desiredState == .present { return .preservedNonMember }
                    if status == .planning, desiredState == .absent {
                        try await client.deleteMediaListEntry(entryID: entry.id, accessToken: tokens.accessToken)
                    }
                } else if desiredState == .present {
                    try await client.saveMediaListEntry(
                        mediaId: media.id, userID: result.Viewer.id, status: .planning, progress: nil, accessToken: tokens.accessToken
                    )
                }
                try validate()
                return .confirmed
            }
        } catch TrackerHistoryExportError.unsupported {
            throw WatchlistDestinationError.permanent
        } catch let error as WatchlistDestinationError {
            throw error
        } catch AppError.unauthorized {
            throw WatchlistDestinationError.authenticationRequired
        } catch AppError.rateLimited(let retryAfter) {
            // Answering a throttle with more requests is the one response
            // guaranteed to make it worse; this parks the whole destination.
            throw WatchlistDestinationError.rateLimited(retryAfter: retryAfter)
        } catch {
            throw WatchlistDestinationError.transient
        }
    }

    private static func mediaIDs(for externalID: WatchlistExternalID) async throws -> AnimeMappedIDs {
        guard let id = Int(externalID.value), id > 0 else { throw WatchlistDestinationError.permanent }
        switch externalID.namespace {
        case .aniList:
            return .init(anilist: id)
        case .myAnimeList:
            return .init(mal: id)
        case .aniDB:
            let ids = await AnimeIDMapper.shared.enrich(.init(anidb: id))
            guard ids.anilist != nil || ids.mal != nil else { throw WatchlistDestinationError.transient }
            return ids
        default:
            throw WatchlistDestinationError.permanent
        }
    }

    private func accessToken() throws -> String {
        guard let tokens = tokenStore.load() else {
            throw WatchlistDestinationError.authenticationRequired
        }
        return tokens.accessToken
    }

    private func userID(accessToken: String) async throws -> Int {
        let credentialIdentity =
            WatchlistReconciliationIdentity.credential(accessToken)
        if let cachedUserID,
           cachedUserCredentialIdentity == credentialIdentity {
            return cachedUserID
        }
        do {
            let viewer = try await client.viewer(accessToken: accessToken)
            cachedUserID = viewer.id
            cachedUserCredentialIdentity = credentialIdentity
            return viewer.id
        } catch AppError.unauthorized {
            throw WatchlistDestinationError.authenticationRequired
        } catch AppError.rateLimited(let retryAfter) {
            // Answering a throttle with more requests is the one response
            // guaranteed to make it worse; this parks the whole destination.
            throw WatchlistDestinationError.rateLimited(retryAfter: retryAfter)
        } catch {
            throw WatchlistDestinationError.transient
        }
    }

    private func entry(
        from planning: AniListPlanningEntry
    ) throws -> WatchlistDestinationEntry {
        let media = planning.media
        let mediaID = media.id
        guard mediaID > 0 else {
            throw WatchlistDestinationError.transient
        }
        var externalIDs: [WatchlistExternalID] = []
        if let id = WatchlistExternalID(namespace: .aniList, value: String(mediaID)) {
            externalIDs.append(id)
        }
        if let mal = media.idMal,
           let id = WatchlistExternalID(namespace: .myAnimeList, value: String(mal)) {
            externalIDs.append(id)
        }
        guard let first = externalIDs.sorted().first,
              let binding = WatchlistDestinationBinding(
                destinationID: id,
                opaqueValue: "series|\(first.namespace.rawValue)|\(first.value)"
              ) else {
            throw WatchlistDestinationError.transient
        }
        // English where the viewer's catalogue would use it, romaji otherwise —
        // this is only a presentation fallback for a title the library has not
        // matched, so the readable one wins.
        let title = media.title?.english ?? media.title?.romaji
        guard let entry = WatchlistDestinationEntry(
            kind: .series,
            externalIDs: externalIDs.sorted(),
            binding: binding,
            presentation: title.map {
                MediaAliasPresentation(title: $0, year: media.seasonYear)
            }
        ) else {
            throw WatchlistDestinationError.transient
        }
        return entry
    }

    private static func parse(
        _ value: String
    ) -> (kind: MediaItemKind, externalID: WatchlistExternalID)? {
        let parts = value.split(
            separator: "|",
            omittingEmptySubsequences: false
        )
        guard parts.count == 3,
              let kind = MediaItemKind(rawValue: String(parts[0])),
              kind == .movie || kind == .series,
              let namespace = WatchlistExternalID.Namespace(
                rawValue: String(parts[1])
              ),
              let externalID = WatchlistExternalID(
                namespace: namespace,
                value: String(parts[2])
              ) else { return nil }
        return (kind, externalID)
    }
}

extension AniListWatchlistDestination: DroppedShowDestination {
    public func fetchDroppedShows() async throws -> [DroppedShowEntry] {
        let generation = activation.profileGeneration
        let token = try accessToken()
        let userID = try await userID(accessToken: token)
        guard generation == activation.profileGeneration, try accessToken() == token else {
            throw WatchlistDestinationError.authenticationRequired
        }
        let entries: [AniListPlanningEntry]
        do {
            entries = try await client.listEntries(status: .dropped, userID: userID, accessToken: token)
        } catch let error as WatchlistDestinationError {
            throw error
        } catch AppError.unauthorized {
            throw WatchlistDestinationError.authenticationRequired
        } catch AppError.rateLimited(let retryAfter) {
            throw WatchlistDestinationError.rateLimited(retryAfter: retryAfter)
        } catch {
            throw WatchlistDestinationError.transient
        }
        guard generation == activation.profileGeneration, try accessToken() == token else {
            throw WatchlistDestinationError.authenticationRequired
        }
        return try entries.map { dropped in
            let entry = try entry(from: dropped)
            return DroppedShowEntry(
                externalIDs: entry.externalIDs, title: entry.presentation?.title, year: entry.presentation?.year,
                droppedAt: dropped.updatedAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
            )
        }
    }

    /// Marks the anime Dropped, or puts a dropped one back on Watching
    /// (Planning when nothing has been watched).
    public func applyDropped(
        _ dropped: Bool, to binding: WatchlistDestinationBinding, expectedReconciliationScope: String
    ) async throws {
        guard binding.destinationID == id, let parsed = Self.parse(binding.opaqueValue), parsed.kind == .series else {
            throw WatchlistDestinationError.permanent
        }
        let generation = activation.profileGeneration
        guard let tokens = tokenStore.load(), reconciliationScope == expectedReconciliationScope else {
            throw WatchlistDestinationError.authenticationRequired
        }
        let validate: @Sendable () throws -> Void = { [self] in
            try Task.checkCancellation()
            guard activation.profileGeneration == generation, tokenStore.load() == tokens,
                  reconciliationScope == expectedReconciliationScope else {
                throw WatchlistDestinationError.authenticationRequired
            }
        }
        do {
            try validate()
            let ids = try await Self.mediaIDs(for: parsed.externalID)
            try await AniListClient.mutationGate.runUnlessCancelled { [client] in
                let result = try await client.listTarget(
                    mediaID: ids.anilist, malID: ids.mal, kind: nil,
                    accessToken: tokens.accessToken, validateScope: validate
                )
                guard let media = result.Media else { throw WatchlistDestinationError.permanent }
                try validate()
                let current = try media.mediaListEntry?.observation().mutationListProgress()
                if dropped {
                    guard current?.status != .dropped else { return }
                    try await client.saveMediaListEntry(
                        mediaId: media.id, userID: result.Viewer.id, status: .dropped, progress: nil,
                        accessToken: tokens.accessToken
                    )
                } else {
                    guard let current, current.status == .dropped else { return }
                    try await client.saveMediaListEntry(
                        mediaId: media.id, userID: result.Viewer.id,
                        status: (current.episodesWatched ?? 0) > 0 ? .current : .planning, progress: nil,
                        accessToken: tokens.accessToken
                    )
                }
                try validate()
            }
        } catch TrackerHistoryExportError.unsupported {
            throw WatchlistDestinationError.permanent
        } catch let error as WatchlistDestinationError {
            throw error
        } catch AppError.unauthorized {
            throw WatchlistDestinationError.authenticationRequired
        } catch AppError.rateLimited(let retryAfter) {
            throw WatchlistDestinationError.rateLimited(retryAfter: retryAfter)
        } catch {
            throw WatchlistDestinationError.transient
        }
    }
}

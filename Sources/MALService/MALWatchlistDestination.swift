import CoreModels
import CoreNetworking
import Foundation

/// Reads MyAnimeList's plan-to-watch list and applies local watchlist changes
/// only to absent or planning entries; playback and history have separate rules.
///
/// Anime-only by construction, the same way ``AniListWatchlistDestination`` is:
/// ``resolve(_:)`` answers `nil` unless the title carries a MAL id, and the
/// reconciler reads that as "this destination has nothing to say about this
/// title". Nothing in the app has to classify what counts as anime.
///
/// Unlike AniList, MAL tokens DO expire and carry a refresh token, so this
/// refreshes on demand — the same shape as Trakt's destination.
public actor MALWatchlistDestination:
    WatchlistDestination, WatchlistReconciliationScopedApplying {
    public nonisolated let id: WatchlistDestinationID
    public nonisolated var reconciliationScope: String {
        id.rawValue + "#" + (
            tokenStore.load()?.stableAccountIdentity ?? "disconnected"
        )
    }
    /// MAL's API indexes only its own ids, but ``AnimeIDMapper`` translates the
    /// other anime catalogues into one — the same keyless, cached lookup the
    /// scrobbler already uses. That is what makes this work for real libraries:
    /// Jellyfin and Plex anime (Shoko especially) usually carry only AniDB, so a
    /// MAL-only destination would decline nearly everything the viewer owns.
    public nonisolated let capabilities = WatchlistDestinationCapabilities(
        readable: true,
        writable: true,
        removable: true,
        bindingRequirement: .globalExternalIdentity,
        globalIdentityNamespaces: [.myAnimeList, .aniDB, .aniList]
    )

    private let client: MALClient
    private let auth: MALAuthService
    private let tokenStore: MALTokenStoring
    private let profileGeneration: MALProfileGeneration

    public init(
        config: MALConfig,
        http: HTTPClient,
        tokenStore: MALTokenStoring
    ) {
        self.init(
            config: config,
            http: http,
            tokenStore: tokenStore,
            profileGeneration: MALProfileGeneration()
        )
    }

    init(
        config: MALConfig,
        http: HTTPClient,
        tokenStore: MALTokenStoring,
        profileGeneration: MALProfileGeneration
    ) {
        id = WatchlistDestinationID(rawValue: "myanimelist")!
        client = MALClient(config: config, http: http)
        auth = MALAuthService(config: config, http: http)
        self.tokenStore = tokenStore
        self.profileGeneration = profileGeneration
    }

    public func fetchEntries() async throws -> [WatchlistDestinationEntry] {
        let scope = reconciliationScope
        let generation = profileGeneration.current
        return try await MALClient.mutationGate.runUnlessCancelled { [self] in
            let token = try await currentAccessToken(scope: scope, generation: generation)
            let entries = try await fetchEntriesUnserialized(accessToken: token)
            try validateToken(token, scope: scope, generation: generation)
            return entries
        }
    }

    private func fetchEntriesUnserialized(accessToken: String) async throws
        -> [WatchlistDestinationEntry] {
        let response = try await client.planToWatch(accessToken: accessToken)
        guard let values = response.data else {
            throw WatchlistDestinationError.transient
        }
        var entries: [WatchlistDestinationEntry] = []
        entries.reserveCapacity(values.count)
        for value in values {
            // A malformed record cannot safely become authoritative absence.
            guard let entry = entry(from: value) else {
                throw WatchlistDestinationError.transient
            }
            entries.append(entry)
        }
        return entries
    }

    public func resolve(
        _ target: WatchlistMutationTarget
    ) async throws -> WatchlistDestinationBinding? {
        // Series only — see AniList's destination for why an anime film in the
        // viewer's library is more likely a mismatch than a genuine match.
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
        let generation = profileGeneration.current
        return try await MALClient.mutationGate.runUnlessCancelled { [self] in
            guard generation == profileGeneration.current, reconciliationScope == expectedReconciliationScope else {
                throw WatchlistDestinationError.authenticationRequired
            }
            return try await applyUnserialized(
                desiredState,
                to: binding,
                expectedReconciliationScope: expectedReconciliationScope, generation: generation
            )
        }
    }

    private func applyUnserialized(
        _ desiredState: WatchlistDesiredState,
        to binding: WatchlistDestinationBinding,
        expectedReconciliationScope: String, generation: UInt64
    ) async throws -> WatchlistApplyOutcome {
        guard binding.destinationID == id,
              let parsed = Self.parse(binding.opaqueValue) else {
            throw WatchlistDestinationError.permanent
        }
        guard reconciliationScope == expectedReconciliationScope else {
            throw WatchlistDestinationError.authenticationRequired
        }
        guard let animeID = await Self.malID(for: parsed.externalID) else {
            // No MAL id exists for this title, or the mapping service has never
            // heard of it. Permanent: the same lookup will keep answering the
            // same way, and retrying forever helps nobody.
            throw WatchlistDestinationError.permanent
        }
        guard generation == profileGeneration.current, reconciliationScope == expectedReconciliationScope else {
            throw WatchlistDestinationError.authenticationRequired
        }
        let token = try await currentAccessToken(scope: expectedReconciliationScope, generation: generation)
        let validate: @Sendable () throws -> Void = { [self] in
            try Task.checkCancellation()
            try validateToken(token, scope: expectedReconciliationScope, generation: generation)
        }
        do {
            let result = try await client.listTarget(animeID, kind: nil, accessToken: token, validateScope: validate)
            let existing = try result.state.observations.first?.mutationListProgress()
            try validate()
            if let existing, existing.status != .planning, desiredState == .present { return .preservedNonMember }
            if existing == nil, desiredState == .present {
                try await client.updateAnimeListStatus(
                    animeID: animeID,
                    status: .planToWatch,
                    numWatchedEpisodes: nil,
                    accessToken: token
                )
            } else if existing?.status == .planning, desiredState == .absent {
                do {
                    try await client.deleteAnimeListStatus(animeID: animeID, accessToken: token)
                } catch AppError.notFound { /* Already removed. */ }
            }
            try validate()
            return .confirmed
        } catch let error as WatchlistDestinationError {
            throw error
        } catch TrackerHistoryExportError.unsupported {
            throw WatchlistDestinationError.permanent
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

    /// The MAL id for `externalID`, translating from another anime catalogue when
    /// the library did not record one. Never guesses: an id it cannot translate
    /// yields `nil` rather than something plausible-looking, because a wrong id
    /// puts the wrong show on the viewer's list.
    private static func malID(for externalID: WatchlistExternalID) async -> Int? {
        switch externalID.namespace {
        case .myAnimeList:
            return Int(externalID.value)
        case .aniDB:
            guard let anidb = Int(externalID.value) else { return nil }
            return await AnimeIDMapper.shared.enrich(
                AnimeMappedIDs(anidb: anidb)
            ).mal
        case .aniList:
            guard let anilist = Int(externalID.value) else { return nil }
            return await AnimeIDMapper.shared.enrich(
                AnimeMappedIDs(anilist: anilist)
            ).mal
        default:
            return nil
        }
    }

    private nonisolated func validateToken(_ token: String, scope: String, generation: UInt64) throws {
        guard generation == profileGeneration.current, let current = tokenStore.load(),
              scope == id.rawValue + "#" + current.stableAccountIdentity else {
            throw WatchlistDestinationError.authenticationRequired
        }
        // A refresh in another adapter invalidates the read, not the sign-in.
        guard current.accessToken == token else { throw WatchlistDestinationError.transient }
    }

    private func currentAccessToken(scope: String, generation: UInt64) async throws -> String {
        guard profileGeneration.current == generation, let tokens = tokenStore.load(),
              scope == id.rawValue + "#" + tokens.stableAccountIdentity else {
            throw WatchlistDestinationError.authenticationRequired
        }
        guard tokens.isExpired else { return tokens.accessToken }
        do {
            let refreshed = try await auth.refresh(tokens.refreshToken)
                .inheritingAccountIdentity(from: tokens)
            guard try profileGeneration.performIfCurrent(
                generation,
                operation: {
                    guard tokenStore.load() == tokens else { throw CancellationError() }
                    try tokenStore.save(refreshed)
                }
            ) else { throw CancellationError() }
            return refreshed.accessToken
        } catch is CancellationError {
            throw WatchlistDestinationError.transient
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
        from listEntry: MALAnimeListEntry
    ) -> WatchlistDestinationEntry? {
        guard let node = listEntry.node,
              let animeID = node.id,
              let external = WatchlistExternalID(
                namespace: .myAnimeList,
                value: String(animeID)
              ),
              let binding = WatchlistDestinationBinding(
                destinationID: id,
                opaqueValue: "series|\(external.namespace.rawValue)|\(external.value)"
              ) else { return nil }
        return WatchlistDestinationEntry(
            kind: .series,
            externalIDs: [external],
            binding: binding,
            presentation: node.title.map {
                MediaAliasPresentation(title: $0, year: node.startSeason?.year)
            }
        )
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

extension MALWatchlistDestination: DroppedShowDestination {
    public func fetchDroppedShows() async throws -> [DroppedShowEntry] {
        let scope = reconciliationScope
        let generation = profileGeneration.current
        return try await MALClient.mutationGate.runUnlessCancelled { [self] in
            let token = try await currentAccessToken(scope: scope, generation: generation)
            let response: MALAnimeListResponse
            do {
                response = try await client.droppedAnime(accessToken: token)
            } catch let error as WatchlistDestinationError {
                throw error
            } catch AppError.unauthorized {
                throw WatchlistDestinationError.authenticationRequired
            } catch AppError.rateLimited(let retryAfter) {
                throw WatchlistDestinationError.rateLimited(retryAfter: retryAfter)
            } catch {
                throw WatchlistDestinationError.transient
            }
            try validateToken(token, scope: scope, generation: generation)
            guard let values = response.data else { throw WatchlistDestinationError.transient }
            return try values.map { value in
                guard let node = value.node, let animeID = node.id,
                      let external = WatchlistExternalID(namespace: .myAnimeList, value: String(animeID)) else {
                    throw WatchlistDestinationError.transient
                }
                return DroppedShowEntry(
                    externalIDs: [external], title: node.title, year: node.startSeason?.year,
                    droppedAt: value.listStatus?.updatedAt.flatMap(Self.parseTimestamp)
                )
            }
        }
    }

    /// Marks the anime Dropped, or puts a dropped one back on Watching
    /// (Plan to Watch when nothing has been watched).
    public func applyDropped(
        _ dropped: Bool, to binding: WatchlistDestinationBinding, expectedReconciliationScope: String
    ) async throws {
        let generation = profileGeneration.current
        try await MALClient.mutationGate.runUnlessCancelled { [self] in
            guard binding.destinationID == id, let parsed = Self.parse(binding.opaqueValue), parsed.kind == .series else {
                throw WatchlistDestinationError.permanent
            }
            guard generation == profileGeneration.current, reconciliationScope == expectedReconciliationScope else {
                throw WatchlistDestinationError.authenticationRequired
            }
            guard let animeID = await Self.malID(for: parsed.externalID) else { throw WatchlistDestinationError.permanent }
            let token = try await currentAccessToken(scope: expectedReconciliationScope, generation: generation)
            let validate: @Sendable () throws -> Void = { [self] in
                try Task.checkCancellation()
                try validateToken(token, scope: expectedReconciliationScope, generation: generation)
            }
            do {
                let result = try await client.listTarget(animeID, kind: nil, accessToken: token, validateScope: validate)
                let current = try result.state.observations.first?.mutationListProgress()
                try validate()
                if dropped ? current?.status == .dropped : current?.status != .dropped { return }
                let restored: MALAnimeStatus = (current?.episodesWatched ?? 0) > 0 ? .watching : .planToWatch
                try await client.updateAnimeListStatus(
                    animeID: animeID, status: dropped ? .dropped : restored, numWatchedEpisodes: nil, accessToken: token
                )
                try validate()
            } catch let error as WatchlistDestinationError {
                throw error
            } catch TrackerHistoryExportError.unsupported {
                throw WatchlistDestinationError.permanent
            } catch AppError.unauthorized {
                throw WatchlistDestinationError.authenticationRequired
            } catch AppError.rateLimited(let retryAfter) {
                throw WatchlistDestinationError.rateLimited(retryAfter: retryAfter)
            } catch {
                throw WatchlistDestinationError.transient
            }
        }
    }

    private static func parseTimestamp(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)
    }
}

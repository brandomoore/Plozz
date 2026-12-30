import CoreModels
import CoreNetworking
import Foundation

public actor AniListWatchlistDestination:
    WatchlistDestination, WatchlistReconciliationScopedApplying {
    public nonisolated let id: WatchlistDestinationID
    public nonisolated var reconciliationScope: String {
        let identity = tokenStore.load().map {
            WatchlistReconciliationIdentity.credential($0.accessToken)
        } ?? "disconnected"
        return id.rawValue + "#" + identity
    }
    /// AniList cannot look up AniDB IDs directly, but AnimeIDMapper translates them for
    /// libraries that supply no other anime ID.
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

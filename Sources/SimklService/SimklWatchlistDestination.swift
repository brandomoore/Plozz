import CoreModels
import CoreNetworking
import Foundation

/// Simkl’s remove-from-list operation removes the title from every list, not just Plan to Watch.
public actor SimklWatchlistDestination:
    WatchlistDestination, WatchlistReconciliationScopedApplying {
    public nonisolated let id: WatchlistDestinationID
    public nonisolated var reconciliationScope: String {
        let identity = tokenStore.load().map {
            WatchlistReconciliationIdentity.credential($0.accessToken)
        } ?? "disconnected"
        return id.rawValue + "#" + identity
    }
    public nonisolated let capabilities = WatchlistDestinationCapabilities(
        readable: true,
        writable: true,
        removable: true,
        bindingRequirement: .globalExternalIdentity,
        globalIdentityNamespaces: [.imdb, .tmdb, .tvdb, .aniList, .myAnimeList, .aniDB]
    )

    private let client: SimklClient
    private let tokenStore: SimklTokenStoring

    public init(
        config: SimklConfig,
        http: HTTPClient,
        tokenStore: SimklTokenStoring
    ) {
        self.init(client: SimklClient(config: config, http: http), tokenStore: tokenStore)
    }

    init(client: SimklClient, tokenStore: SimklTokenStoring) {
        id = WatchlistDestinationID(rawValue: "simkl")!
        self.client = client
        self.tokenStore = tokenStore
    }

    public func fetchEntries() async throws -> [WatchlistDestinationEntry] {
        let generation = tokenStore.authorizationGeneration
        let token = try accessToken()
        let validate: @Sendable () async throws -> Void = { [tokenStore] in
            guard tokenStore.authorizationGeneration == generation,
                  tokenStore.load()?.accessToken == token,
                  tokenStore.authorizationGeneration == generation else { throw AppError.unauthorized }
        }
        let movies = try await client.planToWatch(
            type: "movies",
            accessToken: token, validate: validate
        )
        let shows = try await client.planToWatch(
            type: "shows",
            accessToken: token, validate: validate
        )
        let anime = try await client.planToWatch(
            type: "anime",
            accessToken: token, validate: validate
        )
        try await validate()
        let movieValues = movies.movies ?? []
        let showValues = shows.shows ?? []
        let movieEntries = try movieValues.enumerated().map {
            try orderedEntry(
                kind: .movie,
                from: $0.element,
                providerOrder: $0.offset
            )
        }
        let showEntries = try showValues.enumerated().map {
            try orderedEntry(
                kind: .series,
                from: $0.element,
                providerOrder: $0.offset
            )
        }
        let animeEntries = try ((anime.anime ?? []) + (anime.shows ?? [])).enumerated().map {
            try orderedEntry(
                kind: $0.element.animeType == "movie" ? .movie : .series,
                from: $0.element,
                providerOrder: showValues.count + $0.offset
            )
        }
        return (movieEntries + showEntries + animeEntries).sorted {
            switch ($0.addedAt, $1.addedAt) {
            case let (left?, right?) where left != right:
                return left > right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                if $0.kind == $1.kind {
                    return $0.providerOrder < $1.providerOrder
                }
                return $0.kind.rawValue < $1.kind.rawValue
            }
        }.map(\.entry)
    }

    private func orderedEntry(
        kind: MediaItemKind,
        from listEntry: SimklListEntry,
        providerOrder: Int
    ) throws -> SimklOrderedWatchlistEntry {
        let addedAt: Date?
        if let timestamp = listEntry.addedToWatchlistAt {
            guard let parsed = Self.parseTimestamp(timestamp) else {
                throw WatchlistDestinationError.transient
            }
            addedAt = parsed
        } else {
            addedAt = nil
        }
        return SimklOrderedWatchlistEntry(
            entry: try entry(kind: kind, from: listEntry, addedAt: addedAt),
            addedAt: addedAt,
            kind: kind,
            providerOrder: providerOrder
        )
    }

    public func resolve(
        _ target: WatchlistMutationTarget
    ) async throws -> WatchlistDestinationBinding? {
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
        _ = try await applyReportingMembership(
            desiredState, to: binding, expectedReconciliationScope: expectedReconciliationScope
        )
    }

    public func applyReportingMembership(
        _ desiredState: WatchlistDesiredState,
        to binding: WatchlistDestinationBinding,
        expectedReconciliationScope: String
    ) async throws -> WatchlistApplyOutcome {
        let generation = tokenStore.authorizationGeneration
        guard binding.destinationID == id,
              let parsed = Self.parse(binding.opaqueValue) else {
            throw WatchlistDestinationError.permanent
        }
        guard reconciliationScope == expectedReconciliationScope else {
            throw WatchlistDestinationError.authenticationRequired
        }
        let ids = Self.ids(parsed.externalID)
        guard !ids.isEmpty else { throw WatchlistDestinationError.permanent }
        let body = Self.body(
            ids: ids, to: desiredState == .present ? SimklWatchlistStatus.planToWatch : nil,
            isMovie: parsed.kind == .movie
        )
        let token = try accessToken()
        let validate: @Sendable () async throws -> Void = { [self] in
            guard tokenStore.authorizationGeneration == generation,
                  reconciliationScope == expectedReconciliationScope,
                  tokenStore.load()?.accessToken == token,
                  tokenStore.authorizationGeneration == generation else { throw AppError.unauthorized }
        }
        do {
            return try await client.gate.mutations.runUnlessCancelled { [self] in
                let current = try await currentStatus(ids: ids, target: parsed, token: token, validate: validate)
                let isPlanned = current.list == SimklWatchlistStatus.planToWatch
                switch desiredState {
                case .present:
                    // Adding would move a title out of Watching, Completed, On Hold or Dropped.
                    if current.list != nil { return isPlanned ? .confirmed : .preservedNonMember }
                    try await client.addToList(body: body, accessToken: token, validate: validate)
                case .absent:
                    guard isPlanned else { return .confirmed }
                    if current.lastWatchedAt == nil {
                        try await client.removeFromLibrary(body: body, accessToken: token, validate: validate)
                    } else {
                        // Removing a planned rewatch would delete the earlier watch.
                        try await client.addToList(
                            body: Self.body(ids: ids, to: "hold", isMovie: parsed.kind == .movie),
                            accessToken: token, validate: validate
                        )
                    }
                }
                return .confirmed
            }
        } catch let error as WatchlistDestinationError {
            throw error
        } catch AppError.unauthorized {
            throw WatchlistDestinationError.authenticationRequired
        } catch AppError.notFound {
            throw WatchlistDestinationError.permanent
        } catch AppError.rateLimited(let retryAfter) {
            throw WatchlistDestinationError.rateLimited(retryAfter: retryAfter)
        } catch {
            throw WatchlistDestinationError.transient
        }
    }

    private static func body(ids: SimklIDs, to list: String?, isMovie: Bool) -> SimklListMutationBody {
        let entry = SimklListMutationEntry(ids: ids, to: list)
        return isMovie ? .init(movies: [entry], shows: nil) : .init(movies: nil, shows: [entry])
    }

    private func currentStatus(
        ids: SimklIDs, target: (kind: MediaItemKind, externalID: WatchlistExternalID), token: String,
        validate: @escaping @Sendable () async throws -> Void
    ) async throws -> SimklWatchlistStatus {
        let types = switch target.externalID.namespace {
        case .aniList, .myAnimeList, .aniDB: ["anime"]
        default: [target.kind == .movie ? "movie" : "show", "anime"]
        }
        for type in types {
            let status = try await client.watchlistStatus(
                ids: ids, type: type, accessToken: token, validate: validate
            )
            if status.isKnown { return status }
        }
        throw WatchlistDestinationError.permanent
    }

    private func accessToken() throws -> String {
        guard let tokens = tokenStore.load() else {
            throw WatchlistDestinationError.authenticationRequired
        }
        return tokens.accessToken
    }

    private func entry(
        kind: MediaItemKind,
        from listEntry: SimklListEntry,
        addedAt: Date?
    ) throws -> WatchlistDestinationEntry {
        guard let title = listEntry.title else {
            throw WatchlistDestinationError.transient
        }
        let externalIDs = Self.externalIDs(title.ids)
        guard let first = externalIDs.first,
              let binding = WatchlistDestinationBinding(
                destinationID: id,
                opaqueValue: "\(kind.rawValue)|\(first.namespace.rawValue)|\(first.value)"
              ) else {
            throw WatchlistDestinationError.transient
        }
        guard let entry = WatchlistDestinationEntry(
            kind: kind,
            externalIDs: externalIDs,
            binding: binding,
            presentation: title.title.map {
                MediaAliasPresentation(title: $0, year: title.year)
            },
            addedAt: addedAt
        ) else {
            throw WatchlistDestinationError.transient
        }
        return entry
    }

    private static func externalIDs(
        _ ids: SimklResponseIDs?
    ) -> [WatchlistExternalID] {
        guard let ids else { return [] }
        return [
            ids.imdb.flatMap { WatchlistExternalID(namespace: .imdb, value: $0) },
            ids.tmdb.flatMap { WatchlistExternalID(namespace: .tmdb, value: $0.value) },
            ids.tvdb.flatMap { WatchlistExternalID(namespace: .tvdb, value: $0.value) },
            ids.mal.flatMap {
                WatchlistExternalID(namespace: .myAnimeList, value: $0.value)
            },
            ids.anilist.flatMap {
                WatchlistExternalID(namespace: .aniList, value: $0.value)
            },
            ids.anidb.flatMap {
                WatchlistExternalID(namespace: .aniDB, value: $0.value)
            },
        ].compactMap { $0 }.sorted()
    }

    private static func ids(_ externalID: WatchlistExternalID) -> SimklIDs {
        switch externalID.namespace {
        case .imdb:
            guard externalID.value.hasPrefix("tt"),
                  !externalID.value.dropFirst(2).isEmpty,
                  externalID.value.dropFirst(2).allSatisfy(\.isNumber)
            else { return SimklIDs() }
            return SimklIDs(imdb: externalID.value)
        case .tmdb:
            return SimklIDs(tmdb: Int(externalID.value))
        case .tvdb:
            return SimklIDs(tvdb: Int(externalID.value))
        case .aniList:
            return SimklIDs(anilist: Int(externalID.value))
        case .myAnimeList:
            return SimklIDs(mal: Int(externalID.value))
        case .aniDB:
            return SimklIDs(anidb: Int(externalID.value))
        case .trakt, .plex, .wetrakr:
            return SimklIDs()
        }
    }

    private static func parseTimestamp(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let wholeSeconds = ISO8601DateFormatter()
        wholeSeconds.formatOptions = [.withInternetDateTime]
        return wholeSeconds.date(from: value)
    }

    private struct SimklOrderedWatchlistEntry {
        let entry: WatchlistDestinationEntry
        let addedAt: Date?
        let kind: MediaItemKind
        let providerOrder: Int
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

extension SimklWatchlistDestination: DroppedShowDestination {
    public func fetchDroppedShows() async throws -> [DroppedShowEntry] {
        let generation = tokenStore.authorizationGeneration
        let token = try accessToken()
        let validate: @Sendable () async throws -> Void = { [tokenStore] in
            guard tokenStore.authorizationGeneration == generation,
                  tokenStore.load()?.accessToken == token else { throw AppError.unauthorized }
        }
        do {
            let shows = try await client.allItems(type: "shows", status: "dropped", accessToken: token, validate: validate)
            let anime = try await client.allItems(type: "anime", status: "dropped", accessToken: token, validate: validate)
            try await validate()
            return ((shows.shows ?? []) + (anime.anime ?? []) + (anime.shows ?? [])).compactMap { entry in
                guard let title = entry.title else { return nil }
                let ids = Self.externalIDs(title.ids)
                return ids.isEmpty ? nil : DroppedShowEntry(externalIDs: ids, title: title.title, year: title.year)
            }
        } catch AppError.unauthorized {
            throw WatchlistDestinationError.authenticationRequired
        } catch AppError.rateLimited(let retryAfter) {
            throw WatchlistDestinationError.rateLimited(retryAfter: retryAfter)
        } catch let error as WatchlistDestinationError {
            throw error
        } catch {
            throw WatchlistDestinationError.transient
        }
    }

    public func applyDropped(
        _ dropped: Bool, to binding: WatchlistDestinationBinding, expectedReconciliationScope: String
    ) async throws {
        let generation = tokenStore.authorizationGeneration
        guard binding.destinationID == id, let parsed = Self.parse(binding.opaqueValue), parsed.kind == .series else {
            throw WatchlistDestinationError.permanent
        }
        guard reconciliationScope == expectedReconciliationScope else {
            throw WatchlistDestinationError.authenticationRequired
        }
        let ids = Self.ids(parsed.externalID)
        guard !ids.isEmpty else { throw WatchlistDestinationError.permanent }
        let body = SimklListMutationBody(
            movies: nil, shows: [SimklListMutationEntry(ids: ids, to: dropped ? "dropped" : "watching")]
        )
        let token = try accessToken()
        let validate: @Sendable () async throws -> Void = { [self] in
            guard tokenStore.authorizationGeneration == generation,
                  reconciliationScope == expectedReconciliationScope,
                  tokenStore.load()?.accessToken == token else { throw AppError.unauthorized }
        }
        do {
            try await client.addToList(body: body, accessToken: token, validate: validate)
        } catch AppError.unauthorized {
            throw WatchlistDestinationError.authenticationRequired
        } catch AppError.notFound {
            throw WatchlistDestinationError.permanent
        } catch AppError.rateLimited(let retryAfter) {
            throw WatchlistDestinationError.rateLimited(retryAfter: retryAfter)
        } catch {
            throw WatchlistDestinationError.transient
        }
    }
}

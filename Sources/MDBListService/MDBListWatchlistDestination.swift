import CoreModels
import CoreNetworking
import Foundation

extension MDBListService {
    public var watchlistDestination: MDBListWatchlistDestination? {
        guard let admission = watchlistAdmissionID, let client else { return nil }
        if let watchlistCache, watchlistCache.reconciliationScope == admission { return watchlistCache }
        let destination = MDBListWatchlistDestination(client: client, scope: admission) { [weak self] in
            guard let self, self.permitsTracking(), self.watchlistAdmissionID == admission, !OfflineMode.shared.isEnabled else {
                throw WatchlistDestinationError.authenticationRequired
            }
        }
        watchlistCache = destination
        return destination
    }
}

private struct WatchlistBinding: Codable, Hashable, Sendable {
    let kind: MediaItemKind
    let ids: MDBListTrackingIDs

    func encoded(for id: WatchlistDestinationID) throws -> WatchlistDestinationBinding {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let binding = WatchlistDestinationBinding(
            destinationID: id, opaqueValue: try encoder.encode(self).base64EncodedString()
        ) else { throw WatchlistDestinationError.permanent }
        return binding
    }

    func matches(_ entry: WatchlistDestinationEntry) -> Bool {
        kind == entry.kind && !Set(ids.externalIDs).isDisjoint(with: entry.externalIDs)
            && !ids.externalIDs.contains { id in
                entry.externalIDs.contains { $0.namespace == id.namespace && $0.value != id.value }
            }
    }
}

extension MDBListClient {
    public func setWatchlisted(_ included: Bool, tmdbID: Int, kind: MediaItemKind) async throws {
        guard tmdbID > 0, kind == .movie || kind == .series else { throw AppError.invalidResponse }
        try await writeWatchlist(included, items: [.init(kind: kind, ids: .init(tmdb: tmdbID))])
    }

    fileprivate func writeWatchlist(_ included: Bool, items: [WatchlistBinding]) async throws {
        struct Item: Encodable, Sendable { let ids: MDBListTrackingIDs }
        struct Receipt: Decodable, Sendable {
            let added: Int?
            let existing: Int?
            let removed: Int?
            let deleted: Int?
            let not_found: Int?
        }
        let body = Dictionary(grouping: items) { $0.kind == .movie ? "movies" : "shows" }
            .mapValues { $0.map { Item(ids: $0.ids) } }
        let receipt: Receipt
        do {
            receipt = try await post("/watchlist/items/\(included ? "add" : "remove")", body: body)
        } catch {
            for item in items {
                await stateCache.update(kind: item.kind, tmdbID: item.ids.tmdb) { _ in nil }
            }
            throw error
        }
        let count = included ? receipt.added : (receipt.removed ?? receipt.deleted)
        let existing = included ? receipt.existing ?? 0 : 0
        let confirmed = (receipt.not_found ?? 0) == 0 && (0...items.count).contains(existing)
            && count == items.count - existing
        for item in items {
            await stateCache.update(kind: item.kind, tmdbID: item.ids.tmdb) { state in
                confirmed ? .init(id: state.id, rating: state.personalRating, rating_precise: nil, watchlist: included) : nil
            }
        }
        guard confirmed else { throw MDBListCatalogError.unconfirmedWrite }
        try await validateConnection()
    }
}

public actor MDBListWatchlistDestination: WatchlistBatchApplying {
    public nonisolated let id = WatchlistDestinationID(rawValue: "mdblist")!
    public nonisolated let maximumBatchSize = 50
    public nonisolated let capabilities = WatchlistDestinationCapabilities(
        readable: true, writable: true, removable: true, bindingRequirement: .globalExternalIdentity,
        globalIdentityNamespaces: [.tmdb, .imdb, .tvdb]
    )
    public nonisolated let reconciliationScope: String
    private let client: MDBListClient
    private let validate: @MainActor @Sendable () throws -> Void
    private let operations = ConcurrencyLimiter(limit: 1)

    init(client: MDBListClient, scope: String, validate: @escaping @MainActor @Sendable () throws -> Void) {
        self.client = client
        self.reconciliationScope = scope
        self.validate = validate
    }

    private func scoped<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        do {
            return try await operations.run { [validate] in
                try await MDBListClient.$validateScope.withValue({ try await validate() }) {
                    try await validate()
                    let value = try await operation()
                    try await validate()
                    return value
                }
            }
        } catch let error as WatchlistDestinationError { throw error }
        catch AppError.unauthorized { throw WatchlistDestinationError.authenticationRequired }
        catch AppError.rateLimited(let delay) { throw WatchlistDestinationError.rateLimited(retryAfter: delay) }
        catch AppError.notFound { throw WatchlistDestinationError.unsupportedIdentity }
        catch is CancellationError { throw CancellationError() }
        catch { throw WatchlistDestinationError.transient }
    }

    public func fetchEntries() async throws -> [WatchlistDestinationEntry] {
        try await scoped { try await self.fetch() }
    }

    private func fetch() async throws -> [WatchlistDestinationEntry] {
        var entries: [WatchlistDestinationEntry] = []
        var cursors = Set<String>()
        var cursor: String?
        var expectedTotal: Int?
        var received = 0
        for _ in 0..<100 {
            var query = [URLQueryItem(name: "limit", value: "1000")]
            if let cursor { query.append(.init(name: "cursor", value: cursor)) }
            let response: (value: MDBListItemsResponse, hasMore: Bool?, total: Int?) =
                try await client.getPage("/watchlist/items", query: query)
            let page = response.value
            guard expectedTotal == nil || response.total == nil || expectedTotal == response.total else {
                throw AppError.invalidResponse
            }
            expectedTotal = expectedTotal ?? response.total
            received += page.rows.count
            for row in page.rows {
                guard let title = row.titleValue else {
                    guard (row.adult ?? 0) != 0 || ["season", "episode"].contains(row.mediatype ?? "")
                    else { throw AppError.invalidResponse }
                    continue
                }
                let ids = MDBListTrackingIDs(tmdb: title.tmdbID, imdb: title.imdbID, tvdb: title.tvdbID)
                let kind: MediaItemKind = title.isMovie ? .movie : .series
                guard !ids.externalIDs.isEmpty, let entry = WatchlistDestinationEntry(
                    kind: kind, externalIDs: ids.externalIDs,
                    binding: try WatchlistBinding(kind: kind, ids: ids).encoded(for: id),
                    presentation: .init(title: title.title, year: title.year),
                    attribution: .init(source: .init(rawValue: "mdblist"))
                ) else { throw AppError.invalidResponse }
                entries.append(entry)
            }
            guard let next = page.nextCursor else {
                guard page.hasMore != true, response.hasMore != true,
                      expectedTotal.map({ $0 == received }) ?? (!page.legacy || response.hasMore == false || page.rows.count < 1_000)
                else { throw AppError.invalidResponse }
                return entries
            }
            guard !page.rows.isEmpty, next.utf8.count <= 2_048, cursors.insert(next).inserted else {
                throw AppError.invalidResponse
            }
            cursor = next
        }
        throw AppError.invalidResponse
    }

    public func resolve(_ target: WatchlistMutationTarget) async throws -> WatchlistDestinationBinding? {
        try await validate()
        let values = target.externalIDs.filter { capabilities.globalIdentityNamespaces.contains($0.namespace) }
        guard capabilities.accepts(target.kind), Set(values.map(\.namespace)).count == values.count,
              let ids = MDBListTrackingIDs.from(Dictionary(uniqueKeysWithValues: values.map { ($0.namespace.rawValue, $0.value) }))
        else { return nil }
        return try WatchlistBinding(kind: target.kind, ids: ids).encoded(for: id)
    }

    public func apply(_ state: WatchlistDesiredState, to binding: WatchlistDestinationBinding) async throws {
        try await apply(state, to: binding, expectedReconciliationScope: reconciliationScope)
    }

    public func apply(_ state: WatchlistDesiredState, to binding: WatchlistDestinationBinding,
                      expectedReconciliationScope: String) async throws {
        let results = try await apply(state, to: [binding], idempotencyKey: UUID().uuidString,
                                      expectedReconciliationScope: expectedReconciliationScope)
        try results[0].get()
    }

    public func apply(_ state: WatchlistDesiredState, to bindings: [WatchlistDestinationBinding],
                      idempotencyKey: String, expectedReconciliationScope: String) async throws
        -> [Result<Void, WatchlistDestinationError>] {
        guard expectedReconciliationScope == reconciliationScope else { throw WatchlistDestinationError.authenticationRequired }
        guard (1...maximumBatchSize).contains(bindings.count) else { throw WatchlistDestinationError.permanent }
        let items = try bindings.map { binding -> WatchlistBinding in
            guard binding.destinationID == id, let bytes = Data(base64Encoded: binding.opaqueValue),
                  let item = try? JSONDecoder().decode(WatchlistBinding.self, from: bytes),
                  capabilities.accepts(item.kind), !item.ids.externalIDs.isEmpty else {
                throw WatchlistDestinationError.permanent
            }
            return item
        }
        return try await scoped { [self] in
            let included = state == .present
            do {
                try await client.writeWatchlist(included, items: Array(Set(items)))
                return items.map { _ in .success(()) }
            } catch MDBListCatalogError.unconfirmedWrite {
                // The API gives counts, not per-title failures. A retry after an
                // interrupted removal can also report zero changes.
                let entries = try await fetch()
                return items.map { item in
                    entries.contains(where: item.matches) == included ? .success(()) : .failure(.unsupportedIdentity)
                }
            }
        }
    }
}

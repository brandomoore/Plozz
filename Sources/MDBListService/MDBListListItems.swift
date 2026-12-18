import CoreModels
import Foundation

extension MDBListClient: MDBListReading {
    public func listItems(id: Int, offset: Int, limit: Int) async throws -> MDBListPage {
        guard id > 0, offset >= 0, (1...1000).contains(limit) else { throw MDBListCatalogError.invalidPage }
        try await validateConnection()
        let page = try await listCache.read(id: id, offset: offset, limit: limit, client: self)
        try Task.checkCancellation()
        try await validateConnection()
        return page
    }

    public func refreshLists() async throws {
        try await validateConnection()
        await listCache.expire()
    }
}

/// Owned by one authenticated client. Page tokens never cross connections or go to disk.
actor MDBListListCache {
    private struct Key: Hashable {
        let id: Int
        let offset: Int
        let limit: Int
    }

    private struct Entry {
        let page: MDBListPage
        let cursor: String?
        var expires: Date
    }

    private var entries: [Key: Entry] = [:]
    private var revisions = [Int: Int]()
    private static let lifetime: TimeInterval = 24 * 60 * 60
    private static let capacity = 128

    func invalidate(id: Int) {
        revisions[id, default: 0] &+= 1
        entries = entries.filter { $0.key.id != id }
    }

    func expire() {
        for id in revisions.keys { revisions[id, default: 0] &+= 1 }
        for key in entries.keys { entries[key]?.expires = .distantPast }
    }

    func read(id: Int, offset: Int, limit: Int, client: MDBListClient) async throws -> MDBListPage {
        let key = Key(id: id, offset: offset, limit: limit)
        let prior = entries[key]
        if let prior, prior.expires > Date() { return prior.page }
        let token = revisions[id, default: 0]
        revisions[id] = token
        let cursor = entries.first {
            $0.key.id == id && $0.key.limit == limit && $0.value.page.nextOffset == offset
        }?.value.cursor
        var query = [
            URLQueryItem(name: "unified", value: "true"),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        if let cursor {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        } else if offset > 0 {
            // A direct jump or evicted predecessor can only be addressed by offset.
            query.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        let response: MDBListItemsResponse
        do {
            response = try await client.get("/lists/\(id)/items", query: query)
        } catch {
            guard token == revisions[id] else { throw CancellationError() }
            let failure = error as? AppError
            if failure?.deniesLibraryAccess == true || failure == .notFound {
                invalidate(id: id)
            }
            if let prior, failure == .serverUnreachable || (error as? URLError)?.code == .notConnectedToInternet {
                try Task.checkCancellation()
                return prior.page
            }
            throw error
        }
        guard token == revisions[id] else { throw CancellationError() }
        try Task.checkCancellation()
        let next = response.nextCursor
        if let next, next.utf8.count > 2048 || response.rows.isEmpty || next == cursor || entries.contains(where: {
            $0.key.id == id && $0.key.limit == limit && $0.key.offset < offset && $0.value.cursor == next
        }) {
            throw MDBListCatalogError.invalidPage
        }
        let more = next != nil || (response.hasMore ?? (response.legacy && response.rows.count == limit))
        guard !more || (!response.rows.isEmpty && offset <= Int.max - response.rows.count) else {
            throw MDBListCatalogError.invalidPage
        }
        let page = MDBListPage(
            items: response.rows.compactMap(\.titleValue),
            nextOffset: more ? offset + response.rows.count : nil
        )
        if offset == 0 {
            entries = entries.filter { $0.key.id != id || $0.key.limit != limit }
        }
        if entries.count >= Self.capacity, let oldest = entries.min(by: { $0.value.expires < $1.value.expires }) {
            entries.removeValue(forKey: oldest.key)
        }
        entries[key] = Entry(page: page, cursor: next, expires: Date().addingTimeInterval(Self.lifetime))
        return page
    }
}

struct MDBListItemsResponse: Decodable, Sendable {
    let rows: [Row]
    let hasKnownOrder: Bool
    let nextCursor: String?
    let hasMore: Bool?
    let legacy: Bool

    private struct Pagination: Decodable {
        let next_cursor: String?
        let has_more: Bool?
    }

    private enum CodingKeys: CodingKey {
        case items, unified, movies, shows, seasons, episodes, pagination, next_cursor, has_more
    }

    init(from decoder: Decoder) throws {
        if var array = try? decoder.unkeyedContainer() {
            var values = [Row]()
            while !array.isAtEnd { values.append(try array.decode(Row.self)) }
            rows = values
            hasKnownOrder = true
            nextCursor = nil
            hasMore = nil
            legacy = true
            return
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let unified = try values.decodeIfPresent([Row].self, forKey: .items)
            ?? values.decodeIfPresent([Row].self, forKey: .unified) {
            rows = unified
            hasKnownOrder = true
        } else {
            let buckets: [CodingKeys] = [.movies, .shows, .seasons, .episodes]
            guard buckets.contains(where: values.contains) else { throw MDBListCatalogError.invalidPage }
            let groups = try buckets.map { key in
                try values.decodeIfPresent([Row].self, forKey: key) ?? []
            }.filter { !$0.isEmpty }
            let ordered = groups.flatMap { $0 }.sorted { ($0.rank ?? .max) < ($1.rank ?? .max) }
            rows = ordered
            hasKnownOrder = groups.count <= 1 || Set(ordered.compactMap(\.rank)).count == ordered.count
        }
        let pagination = try values.decodeIfPresent(Pagination.self, forKey: .pagination)
        let cursor = try pagination?.next_cursor ?? values.decodeIfPresent(String.self, forKey: .next_cursor)
        nextCursor = cursor?.isEmpty == false ? cursor : nil
        hasMore = try pagination?.has_more ?? values.decodeIfPresent(Bool.self, forKey: .has_more)
        legacy = pagination == nil && !values.contains(.next_cursor)
    }

    struct Row: Decodable, Sendable {
        struct IDs: Decodable, Sendable {
            let tmdb: Int?
            let imdb: String?
            let tvdb: Int?
        }
        let id: Int?
        let rank: Int?
        let title: String?
        let mediatype: String?
        let release_year: Int?
        let ids: IDs?
        let imdb_id: String?
        let tvdb_id: Int?
        let adult: Int?

        var titleValue: MDBListTitle? {
            guard let title, !title.isEmpty, mediatype == "movie" || mediatype == "show",
                  (adult ?? 0) == 0 else { return nil }
            return MDBListTitle(
                title: title, year: release_year, tmdbID: ids?.tmdb ?? id,
                imdbID: ids?.imdb ?? imdb_id, tvdbID: ids?.tvdb ?? tvdb_id,
                isMovie: mediatype == "movie"
            )
        }
    }
}

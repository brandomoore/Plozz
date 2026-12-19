import CoreModels
import CoreNetworking
import Foundation

public struct MDBListCatalogEntry: Decodable, Sendable, Identifiable {
    public let id: Int
    public let name: String
    public let owner: String?
    public let isPrivate: Bool?
    public let mediaType: String?

    enum CodingKeys: String, CodingKey {
        case id, name
        case owner = "user_name", isPrivate = "private"
        case mediaType = "mediatype"
    }

    public var reference: MDBListReference { MDBListReference(id: id, title: name) }
}

private struct MDBListLinkResponse: Decodable, Sendable {
    let lists: [MDBListCatalogEntry]

    init(from decoder: Decoder) throws {
        // The by-name API can return separate movie and show lists for the same slug.
        if var array = try? decoder.unkeyedContainer() {
            var entries: [MDBListCatalogEntry] = []
            while !array.isAtEnd { entries.append(try array.decode(MDBListCatalogEntry.self)) }
            lists = entries
        } else {
            lists = [try MDBListCatalogEntry(from: decoder)]
        }
    }
}

public enum MDBListCatalogError: Error, Sendable {
    case invalidLink, privateList, unconfirmedWrite, missingTitle, invalidRating, invalidPage
}

extension MDBListService {
    /// Recheck the viewer immediately before dispatch, including after a token refresh.
    package func withCatalogClient<Value: Sendable>(
        connection: String, work: @MainActor (MDBListClient) async throws -> Value
    ) async throws -> Value {
        guard connectionID == connection, let client, permitsTracking() else { throw CancellationError() }
        let revision = connectionRevision
        let validate: @MainActor @Sendable () throws -> Void = { [weak self] in
            guard let self, self.connectionRevision == revision, self.permitsTracking() else {
                throw CancellationError()
            }
        }
        return try await MDBListClient.$validateScope.withValue({ try await validate() }) {
            let result = try await work(client)
            try await client.validateConnection()
            return result
        }
    }
}

struct MDBListCatalogLink {
    let path: String

    init(_ input: String) throws {
        guard let url = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              ["mdblist.com", "www.mdblist.com"].contains(url.host?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil
        else { throw MDBListCatalogError.invalidLink }
        var parts = url.percentEncodedPath.components(separatedBy: "/")
        if parts.last == "" { parts.removeLast() }
        guard parts.count == 4, parts[0] == "", parts[1] == "lists",
              !["user", "share", "official", "recommended"].contains(parts[2].lowercased()),
              parts[2...].allSatisfy({ component in
                  !component.isEmpty && component.utf8.count <= 255 && component != "." && component != ".."
                      && component.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
              })
        else { throw MDBListCatalogError.invalidLink }
        path = "/lists/\(parts[2])/\(parts[3])"
    }
}

public struct MDBListLikedPage: Decodable, Sendable {
    public let lists: [MDBListCatalogEntry]
    private let pagination: Pagination

    private struct Pagination: Decodable, Sendable {
        let offset: Int
        let has_more: Bool
    }

    public var nextOffset: Int? {
        guard pagination.has_more, pagination.offset <= Int.max - lists.count else { return nil }
        return pagination.offset + lists.count
    }
}

public struct MDBListSearchPage: Sendable {
    public let lists: [MDBListCatalogEntry]
    public let nextOffset: Int?
}

public extension MDBListClient {
    func searchPublicLists(
        query: String, offset: Int = 0, limit: Int = 25, allowsDiscovery: Bool
    ) async throws -> MDBListSearchPage {
        guard allowsDiscovery else { throw AppError.accessRestricted }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, offset >= 0, (1...100).contains(limit), offset <= Int.max - limit else {
            throw MDBListCatalogError.invalidPage
        }
        let page: (value: [MDBListCatalogEntry], hasMore: Bool?, total: Int?) = try await getPage(
            "/lists/search", query: [
                URLQueryItem(name: "query", value: term),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "offset", value: String(offset))
            ]
        )
        guard page.value.count <= limit else { throw MDBListCatalogError.invalidPage }
        let end = offset + page.value.count
        let more = page.hasMore ?? page.total.map { end < $0 } ?? (page.value.count == limit)
        guard !more || end > offset else { throw MDBListCatalogError.invalidPage }
        return MDBListSearchPage(
            lists: page.value.filter { $0.isPrivate != true && $0.id > 0 && !$0.name.isEmpty },
            nextOffset: more ? end : nil
        )
    }

    func ownedLists() async throws -> [MDBListCatalogEntry] {
        try await ServerConnectionDiagnostics.shared.capture(
            provider: nil, stage: .mdbListOwnedLists, baseURL: MDBListConfig.apiBaseURL
        ) {
            do {
                return try await get("/lists/user", query: [
                    URLQueryItem(name: "sort", value: "ranked"),
                    URLQueryItem(name: "unified", value: "true")
                ])
            } catch AppError.decoding {
                // Ask for the original lists without twin-list merging. Only a valid array confirms emptiness.
                return try await get("/lists/user")
            }
        }
    }

    func likedLists(offset: Int = 0) async throws -> MDBListLikedPage {
        let result: MDBListLikedPage = try await get("/lists/liked", query: [
            URLQueryItem(name: "limit", value: "100"),
            URLQueryItem(name: "offset", value: String(offset))
        ])
        if let next = result.nextOffset, next <= offset || result.lists.isEmpty {
            throw MDBListCatalogError.invalidPage
        }
        return result
    }

    func publicList(link: String) async throws -> MDBListReference {
        let lists = try await publicLists(link: link)
        guard lists.count == 1, let entry = lists.first else { throw AppError.invalidResponse }
        return entry.reference
    }

    func publicLists(link: String) async throws -> [MDBListCatalogEntry] {
        let route = try MDBListCatalogLink(link)
        let response: MDBListLinkResponse = try await get(route.path)
        guard !response.lists.isEmpty else { throw AppError.notFound }
        let entries = response.lists.filter { $0.isPrivate == false }
        guard !entries.isEmpty else { throw MDBListCatalogError.privateList }
        guard entries.allSatisfy({ $0.id > 0 && !$0.reference.title.isEmpty }),
              Set(entries.map(\.id)).count == entries.count else { throw AppError.invalidResponse }
        return entries
    }
}

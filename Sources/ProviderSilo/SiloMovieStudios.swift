import CoreModels
import Foundation

struct SiloCatalogRuleQuery: Encodable {
    struct Rule: Encodable { let field: String; let op: String; let value: String }
    struct Group: Encodable { let match = "all"; let rules: [Rule] }
    static let maximumLimit = 100
    let source = "query"
    let library_id: String
    let type: String
    let limit: Int
    let groups: [Group]
    var skip_total = false
    var seek: Int?
    var sort: String?
    var order: String?
}

extension SiloProvider: LibraryStudioProviding {
    public func movieStudios(matching query: String, in libraryID: String) async throws -> [LibraryStudio] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !libraryID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        struct Facet: Decodable {
            struct Value: Decodable { let value: String; let count: Int }
            let matches: [String]
            let values: [Value]?
        }
        do {
            let facet: Facet = try await client.request("/catalog/filters/search", query: [
                .init(name: "library_id", value: libraryID), .init(name: "type", value: "movie"),
                .init(name: "facet", value: "studio"), .init(name: "q", value: term),
                .init(name: "limit", value: "100")
            ])
            // Older native servers return scoped prefix matches without ranked counts.
            let names = facet.values?.filter { $0.count > 0 }.map(\.value) ?? facet.matches
            var seen = Set<String>()
            return names.compactMap { name in
                let display = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !display.isEmpty, seen.insert(name).inserted else { return nil }
                // Exact server value, not the normalized display label, is the rule operand.
                return LibraryStudio(id: name, name: display)
            }
        } catch AppError.notFound {
            try Task.checkCancellation()
            try await client.validateLogin()
            return []
        }
    }

    public func studioMovies(_ studio: LibraryStudio, in libraryID: String, page: PageRequest) async throws -> MediaPage {
        guard (0...10_000_000).contains(page.startIndex), page.limit > 0, page.sort.field == .name,
              page.filters.isEmpty else { throw AppError.invalidResponse }
        let empty = MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
        guard !libraryID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !studio.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return empty }

        let query = SiloCatalogRuleQuery(
            library_id: libraryID, type: "movie", limit: min(page.limit, SiloCatalogRuleQuery.maximumLimit),
            groups: [.init(rules: [.init(field: "studio", op: "is", value: studio.id)])],
            seek: page.startIndex, sort: "title", order: page.sort.direction == .ascending ? "asc" : "desc"
        )
        do {
            let response: SiloCatalogPage = try await client.request("/catalog/query", method: .post,
                                                                      body: JSONEncoder().encode(query))
            guard response.total_exact, response.total >= 0,
                  response.items.count <= min(query.limit, max(0, response.total - page.startIndex)),
                  !response.items.isEmpty || page.startIndex >= response.total,
                  response.items.allSatisfy({ item in
                      item.type == "movie" && !item.content_id.isEmpty
                          && item.studios?.contains(where: { $0.caseInsensitiveCompare(studio.id) == .orderedSame }) != false
                  }),
                  Set(response.items.map(\.content_id)).count == response.items.count else { throw AppError.invalidResponse }
            return MediaPage(items: response.items.map { mapCatalogItem($0, libraryID: libraryID) },
                             startIndex: page.startIndex, totalCount: response.total)
        } catch AppError.notFound {
            try Task.checkCancellation()
            try await client.validateLogin()
            return empty
        }
    }
}

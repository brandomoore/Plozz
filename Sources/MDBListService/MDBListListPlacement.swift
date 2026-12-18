import Foundation

public enum MDBListPlacement: Sendable {
    case top, bottom, position(Int)
}

private struct PlacementItem: Encodable, Equatable, Sendable {
    let mediatype: String
    let ids: [String: Int]
}

private struct PlacementRequest: Encodable, Sendable {
    let items: [PlacementItem]
    var position: String?
    var after: PlacementItem?
}

public extension MDBListClient {
    func move(_ title: MDBListTitleIdentity, in list: MDBListCatalogEntry, to placement: MDBListPlacement) async throws {
        guard list.isStatic else { throw MDBListCatalogError.invalidList }
        let item = PlacementItem(mediatype: title.mediaType, ids: title.ids)
        var request = PlacementRequest(items: [item])
        switch placement {
        case .top, .position(1): request.position = "top"
        case .bottom: request.position = "bottom"
        case .position(let number):
            guard number > 1 else { throw MDBListCatalogError.invalidPosition }
            request.after = try await predecessor(of: number, excluding: item, listID: list.id)
        }
        let result: MDBListOrderConfirmation = try await post(
            "/lists/\(list.id)/items/reorder", body: request
        )
        try result.validate()
        await listCache.invalidate(id: list.id)
    }

    // Count the destination in the current list *without* the moving title.
    // The API moves just that title, retaining every other item's relative order.
    private func predecessor(of position: Int, excluding item: PlacementItem, listID: Int) async throws -> PlacementItem {
        var remaining = position - 1
        var cursors = Set<String>()
        var cursor: String?
        let limit = 1000
        for _ in 0..<100 {
            var query = [
                URLQueryItem(name: "unified", value: "true"),
                URLQueryItem(name: "limit", value: String(limit))
            ]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let page: MDBListItemsResponse = try await get("/lists/\(listID)/items", query: query)
            guard page.hasKnownOrder else { throw MDBListCatalogError.invalidPosition }
            for row in page.rows {
                guard let kind = row.mediatype, ["movie", "show", "season", "episode"].contains(kind),
                      let id = row.ids?.tmdb ?? (kind == "movie" || kind == "show" ? row.id : nil),
                      id > 0 else { throw MDBListCatalogError.invalidPosition }
                let candidate = PlacementItem(mediatype: kind, ids: ["tmdb": id])
                if candidate == item { continue }
                remaining -= 1
                if remaining == 0 { return candidate }
            }
            guard let next = page.nextCursor, next.utf8.count <= 2048, !page.rows.isEmpty,
                  cursors.insert(next).inserted else { break }
            cursor = next
        }
        throw MDBListCatalogError.invalidPosition
    }
}

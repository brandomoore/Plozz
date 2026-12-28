import CoreModels
import CoreNetworking
import Foundation

struct MDBListHomeReader: MDBListReading {
    let client: MDBListClient?
    let publicFeeds: MDBListPublicFeeds

    func listItems(id: MDBListReference.ID, offset: Int, limit: Int) async throws -> MDBListPage {
        switch id {
        case let .list(listID):
            guard let client else { throw AppError.unauthorized }
            return try await client.listItems(id: listID, offset: offset, limit: limit)
        case let .publicLink(path, listID):
            if let client, let listID {
                return try await client.listItems(id: listID, offset: offset, limit: limit)
            }
            return try await publicFeeds.page(path, offset: offset, limit: limit)
        }
    }
}

/// The website sends one array, not cursor pages. Keep a bounded snapshot so
/// preview, Home and See All can page through it without repeating the download.
actor MDBListPublicFeeds {
    private struct Snapshot {
        let rows: [MDBListTitle?]
        let expires: Date
    }

    private let http: any HTTPClient
    private var snapshots: [MDBListPublicPath: Snapshot] = [:]
    private var revision = 0

    init(http: any HTTPClient) {
        self.http = http
    }

    func expire() {
        revision &+= 1
        snapshots.removeAll()
    }

    func page(_ path: MDBListPublicPath, offset: Int, limit: Int, now: Date = Date()) async throws -> MDBListPage {
        guard offset >= 0, (1...1000).contains(limit) else { throw MDBListCatalogError.invalidPage }
        try Task.checkCancellation()
        let snapshot: Snapshot
        if let cached = snapshots[path], cached.expires > now {
            snapshot = cached
        } else {
            let startRevision = revision
            var request = Endpoint(
                path: "/lists/\(path.rawValue)/json", headers: ["Accept": "application/json"],
                redirectPolicy: .doNotFollow, allowsRequestCoalescing: true
            )
            request.redactsURLForLogging = true
            request.maximumResponseBytes = 8 * 1024 * 1024
            let (data, response) = try await http.send(request, baseURL: URL(string: "https://mdblist.com")!)
            try Task.checkCancellation()
            guard startRevision == revision else { throw CancellationError() }
            let rows: [MDBListItemsResponse.Row]
            do {
                rows = try JSONDecoder().decode([MDBListItemsResponse.Row].self, from: data)
            } catch let error as DecodingError {
                HTTPResponseDiagnostics.recordDecodeFailure(error, data: data, response: response)
                throw AppError.decoding
            }
            guard rows.isEmpty || rows.contains(where: { $0.mediatype != nil && $0.title != nil }) else {
                throw AppError.invalidResponse
            }
            snapshot = Snapshot(rows: rows.map(\.titleValue), expires: now.addingTimeInterval(MDBListHomeContext.refreshInterval))
            if snapshots.count >= 8, let oldest = snapshots.min(by: { $0.value.expires < $1.value.expires }) {
                snapshots.removeValue(forKey: oldest.key)
            }
            snapshots[path] = snapshot
        }
        let slice = snapshot.rows.dropFirst(offset).prefix(limit)
        return MDBListPage(items: slice.compactMap { $0 }, nextOffset: slice.endIndex < snapshot.rows.count ? slice.endIndex : nil)
    }
}

import CoreModels
import Foundation

public enum MDBListHomeRuntime {
    public static func make(
        reader: any MDBListReading,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        isCurrent: @escaping @MainActor @Sendable () -> Bool,
        allowsDiscovery: @escaping @MainActor @Sendable () -> Bool
    ) -> MDBListHomeContext {
        MDBListHomeContext(isCurrent: isCurrent, allowsDiscovery: allowsDiscovery) { list, start, limit, accounts, visibility in
            let page = try await reader.listItems(id: list.id, offset: start, limit: limit)
            try Task.checkCancellation()
            guard await isCurrent() else { throw CancellationError() }
            guard page.items.count <= limit, page.nextOffset.map({ $0 > start }) ?? true else {
                throw AppError.invalidResponse
            }
            let catalog = page.items.compactMap(\.catalogItem)
            let matched = await DiscoverRuntime.resolveLibrarySources(
                catalog, accounts: accounts, identitySources: identitySources,
                visibility: visibility, isCurrent: isCurrent
            )
            guard matched.count == catalog.count else { throw CancellationError() }
            return HomeRowPage(items: matched, nextOffset: page.nextOffset)
        }
    }
}

private extension MDBListTitle {
    var catalogItem: MediaItem? {
        let kind: MediaItemKind = isMovie ? .movie : .series
        var ids: [String: String] = [:]
        if let tmdbID, tmdbID > 0 { ids["Tmdb"] = String(tmdbID) }
        if let tvdbID, tvdbID > 0 { ids["Tvdb"] = String(tvdbID) }
        if let imdbID = imdbID?.lowercased(), imdbID.hasPrefix("tt"), imdbID.count > 2,
           imdbID.dropFirst(2).allSatisfy({ $0.isASCII && $0.isNumber }) {
            ids["Imdb"] = imdbID
        }
        guard let key = ["Tmdb", "Imdb", "Tvdb"].first(where: { ids[$0] != nil }),
              let value = ids[key], !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return MediaItem(
            id: "mdblist:\(kind.rawValue):\(key):\(value)", title: title, kind: kind, productionYear: year,
            providerIDs: ids, discoverySources: [.mdbList], allowsTitleBasedMetadataMatching: false,
            availability: .unknown, locallyValidatedPlayableSource: false
        )
    }
}

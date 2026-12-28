import Foundation

/// Grouped, limit-only feeds whose results are not stable offset pages.
package protocol HomeLatestSnapshotProviding: MediaProvider {
    func latestSnapshot(inLibraries libraryIDs: [String]?) async throws -> [MediaItem]
}

/// A complete read of the same grouped Recent shelf, not the library catalog.
package protocol HomeGroupedRecentShelfProviding: MediaProvider {
    func completeRecentShelf(in libraryID: String, feed: HomeContentSource.Feed)
        -> (@Sendable () async throws -> [MediaItem])?
}

/// Complete native library shelf for an explicit sort/filter, never a bounded preview.
package protocol HomeLibraryRecentInventoryProviding: MediaProvider {
    func libraryRecentInventory(in libraryID: String, kind: MediaItemKind) async throws -> HomeRowInventory
}

/// Some providers must enumerate a whole directory or history before they can
/// serve even the first page. Pin that enumeration to one authorized traversal.
package protocol HomeRowInventoryProviding: MediaProvider {
    func homeRowInventoryLoader(for source: HomeContentSource) -> (@Sendable () async throws -> HomeRowInventory)?
}

package struct HomeRowInventory: Sendable {
    package let page: @Sendable (_ start: Int, _ limit: Int) async throws -> HomeRowPage

    package init(_ items: [MediaItem], stamp: (@Sendable ([MediaItem]) async -> [MediaItem])? = nil) {
        page = { start, limit in
            let slice = Array(items.dropFirst(start).prefix(limit))
            let end = start + slice.count
            return .init(items: await stamp?(slice) ?? slice, nextOffset: end < items.count ? end : nil,
                         totalCountHint: items.count)
        }
    }

    package init(page: @escaping @Sendable (Int, Int) async throws -> HomeRowPage) {
        self.page = page
    }
}

public enum HomeRowFeed: Sendable {
    case latest(libraryIDs: [String]?)
    case nextUp(libraryID: String)
    case recommendation(libraryID: String, kind: MediaItemKind, browseID: String, anchorIDs: [String] = [])
    case server(ServerHomeSection, excludedLibraryIDs: Set<String>, anchorIDs: [String], browseID: String? = nil)
}

public struct HomeRowPage: Sendable {
    public let items: [MediaItem]
    public let nextOffset: Int?
    /// Scheduling hint only: providers may estimate totals. Returned offsets
    /// remain authoritative, including after filtering or server-side page caps.
    public let totalCountHint: Int?
    /// Only stable offset-based shelves can read ahead; a total does not make grouped prefixes stable.
    package var allowsParallelShelfPages = false

    public init(items: [MediaItem], nextOffset: Int?, totalCountHint: Int? = nil) {
        self.items = items
        self.nextOffset = nextOffset
        self.totalCountHint = totalCountHint
    }

    public init(_ page: MediaPage) throws {
        guard page.startIndex >= 0, page.totalCount >= page.endIndex,
              !page.items.isEmpty || page.startIndex >= page.totalCount else {
            throw AppError.invalidResponse
        }
        items = page.items
        nextOffset = page.endIndex < page.totalCount ? page.endIndex : nil
        totalCountHint = page.totalCount
    }

    /// Limit-only feeds are extended on demand; a fixed server shelf ends when
    /// it returns no lookahead item. Never substitute a different library query.
    public static func prefix(_ items: [MediaItem], startIndex: Int, limit: Int) -> Self {
        let end = startIndex + limit
        return Self(
            items: Array(items.dropFirst(startIndex).prefix(limit)),
            nextOffset: items.count > end ? end : nil
        )
    }
}

public extension MediaProvider {
    package func homeRecentSection(
        in library: MediaLibrary, limit: Int, hideWatched: Bool
    ) async throws -> [LibrarySection] {
        let page = try await libraryRecentlyAddedPage(
            in: library.id, kind: library.kind, startIndex: 0,
            limit: HomeRecentlyAddedPolicy.requestLimit(limit, hideWatched: hideWatched)
        )
        let items = hideWatched ? try await recentlyAddedWatchState(page.items) : page.items
        return items.isEmpty ? [] : [LibrarySection(
            id: "recentlyAdded", title: "Recently Added in \(library.title)",
            localizedTitle: "Recently Added in \(library.title)", style: .poster, items: items
        )]
    }

    package func homeRecommendations(
        in library: AggregatedLibrary, limit: Int, customization: HomeRowCustomization?, discovering: Bool = false
    ) async throws -> [LibrarySection] {
        if customization == nil && !discovering {
            return try await libraryHubs(libraryID: library.library.id, kind: library.library.kind, limit: limit)
        }
        let includeOptional = discovering || customization?.defaults == .legacy || customization?.shown.contains {
            $0.libraryKey == library.key && $0.libraryKind == .hubs
        } == true
        return try await homeHubs(libraryID: library.library.id, kind: library.library.kind,
                                  limit: limit, includeUnpromoted: includeOptional)
    }

    func libraryRecentlyAddedPage(in libraryID: String, kind: MediaItemKind, startIndex: Int, limit: Int) async throws -> HomeRowPage {
        try await catalogRecentlyAddedPage(in: libraryID, kind: kind, startIndex: startIndex, limit: limit)
    }

    func catalogRecentlyAddedPage(in libraryID: String, kind: MediaItemKind, startIndex: Int, limit: Int) async throws -> HomeRowPage {
        let page = try await items(in: libraryID, kind: kind, page: .init(
            startIndex: startIndex, limit: limit, sort: .init(field: .dateAdded, direction: .descending)
        ))
        guard page.startIndex == startIndex, page.items.count <= limit else { throw AppError.invalidResponse }
        return try HomeRowPage(page)
    }

    func homeRowPage(_ feed: HomeRowFeed, startIndex: Int, limit: Int) async throws -> HomeRowPage {
        try await homeRowPrefixPage(feed, startIndex: startIndex, limit: limit)
    }

    func homeRowPrefixPage(_ feed: HomeRowFeed, startIndex: Int, limit: Int) async throws -> HomeRowPage {
        guard startIndex >= 0, limit > 0, limit <= PageRequest.defaultLimit,
              startIndex < Int.max - limit else { throw AppError.invalidResponse }
        let count = startIndex + limit + 1
        let items: [MediaItem]
        switch feed {
        case let .latest(libraries):
            items = try await latest(limit: count, inLibraries: libraries)
        case let .nextUp(library):
            items = try await homeNextUp(libraryID: library, limit: count)
        case let .recommendation(library, kind, browseID, anchors):
            let shelves = try await homeHubs(
                libraryID: library, kind: kind, limit: max(count, anchors.count), includeUnpromoted: true
            )
            guard let shelf = shelves.first(where: {
                $0.browseID == browseID && Set(anchors).isSubset(of: Set($0.items.map(\.id)))
            }) else {
                throw AppError.notFound
            }
            items = shelf.items
        case let .server(section, excluded, _, _):
            items = try await serverHomeItems(section: section, limit: count, excludingLibraryIDs: excluded)
        }
        try Task.checkCancellation()
        return .prefix(items, startIndex: startIndex, limit: limit)
    }
}

import Foundation
import CoreModels
import MediaTransportCore

public protocol ShareCatalogReading: Sendable {
    func hasCompletePlayableInventory() async -> Bool
    func libraryCounts() async -> (movies: Int, tvSeries: Int, animeSeries: Int)
    func populatedLibraries() async -> Set<CatalogLibrary>

    func latest(limit: Int) async -> [MediaItem]

    func latestSnapshot(in libraries: Set<CatalogLibrary>) async throws -> [MediaItem]

    func search(query: String, limit: Int) async -> [MediaItem]
    func search(query: String, limit: Int, in libraries: [CatalogLibrary]) async -> [MediaItem]
    func movieStudios(matching query: String) async throws -> [LibraryStudio]
    func studioMovies(_ studio: LibraryStudio, page: PageRequest) async throws -> MediaPage

    func movies(offset: Int, limit: Int) async -> [MediaItem]

    func movies(
        offset: Int,
        limit: Int,
        sort: CoreModels.SortDescriptor
    ) async -> [MediaItem]

    func series(in library: CatalogLibrary, offset: Int, limit: Int) async -> [MediaItem]

    func series(
        in library: CatalogLibrary,
        offset: Int,
        limit: Int,
        sort: CoreModels.SortDescriptor
    ) async -> [MediaItem]

    func movieCount() async -> Int

    func seriesCount(in library: CatalogLibrary) async -> Int

    func seasons(seriesKey: String) async -> [MediaItem]

    func episodes(seriesKey: String, season: Int) async -> [MediaItem]

    func episodeWatchIdentities(seriesKey: String) async -> [(season: Int, logicalKey: String, fileID: String)]
    func seriesKeys(containingFiles ids: [String]) async -> Set<String>
    func libraryQueryFacets(in library: CatalogLibrary) async throws -> LibraryQueryFacets
    func libraryQueryEpisodes(in library: CatalogLibrary, offset: Int, limit: Int) async throws -> MediaPage

    func item(id: String) async -> MediaItem?

    func itemsWithPerson(id personID: String?, name: String, limit: Int) async -> [MediaItem]
    func searchCreditTitles(query: String, limit: Int, libraries: [CatalogLibrary]) async -> [MediaItem]

    func defaultMovieRelPath(forKey key: String) async -> String?

    func canonicalItemID(_ id: String) async -> String
    /// Missing keys keep their original item ID.
    func canonicalItemIDs(_ ids: [String]) async -> [String: String]

    func watchStateAliases(for itemIDs: [String]) async -> [String: String]

    func containsFileAsset(id: String) async -> Bool

    func extras(ownerID: String) async -> [MediaExtra]

    func extra(fileID: String) async -> MediaExtra?

    func extraResumeBehavior(fileID: String) async -> Bool?

    func browseItems(_ items: [MediaItem]) async -> [MediaItem]

    func foldersWithCovers(_ items: [MediaItem], usingInventory: Bool) async -> [MediaItem]
    func personalVideoPreviews(_ items: [MediaItem], entries: [RemoteFileEntry]) async -> [MediaItem]
}

extension ShareCatalogStore: ShareCatalogReading {}

public extension ShareCatalogReading {
    func canonicalItemIDs(_ ids: [String]) async -> [String: String] {
        var result: [String: String] = [:]
        for id in ids { result[id] = await canonicalItemID(id) }
        return result
    }

    func populatedLibraries() async -> Set<CatalogLibrary> {
        let counts = await libraryCounts()
        var result = Set<CatalogLibrary>()
        if counts.movies > 0 { result.insert(.movies) }
        if counts.tvSeries > 0 { result.insert(.tv) }
        if counts.animeSeries > 0 { result.insert(.anime) }
        return result
    }

    func hasCompletePlayableInventory() async -> Bool { false }
    func movieStudios(matching query: String) async throws -> [LibraryStudio] { [] }
    func studioMovies(_ studio: LibraryStudio, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
    }

    func search(query: String, limit: Int, in libraries: [CatalogLibrary]) async -> [MediaItem] {
        let enabled = Set(libraries.map(ShareCatalogID.library))
        return await search(query: query, limit: limit).filter { $0.libraryID.map(enabled.contains) == true }
    }

    func libraryQueryFacets(in library: CatalogLibrary) async throws -> LibraryQueryFacets { throw AppError.notFound }
    func libraryQueryEpisodes(in library: CatalogLibrary, offset: Int, limit: Int) async throws -> MediaPage { throw AppError.notFound }
    func movies(
        offset: Int,
        limit: Int,
        sort: CoreModels.SortDescriptor
    ) async -> [MediaItem] {
        await movies(offset: offset, limit: limit)
    }

    func series(
        in library: CatalogLibrary,
        offset: Int,
        limit: Int,
        sort: CoreModels.SortDescriptor
    ) async -> [MediaItem] {
        await series(in: library, offset: offset, limit: limit)
    }

    func itemsWithPerson(id personID: String?, name: String, limit: Int) async -> [MediaItem] { [] }
    func searchCreditTitles(query: String, limit: Int, libraries: [CatalogLibrary]) async -> [MediaItem] { [] }

    func extras(ownerID: String) async -> [MediaExtra] { [] }
    func extra(fileID: String) async -> MediaExtra? { nil }
    func extraResumeBehavior(fileID: String) async -> Bool? { nil }
    func browseItems(_ items: [MediaItem]) async -> [MediaItem] { items }
    func foldersWithCovers(_ items: [MediaItem], usingInventory: Bool) async -> [MediaItem] { items }
    func personalVideoPreviews(_ items: [MediaItem], entries: [RemoteFileEntry]) async -> [MediaItem] {
        items
    }
}

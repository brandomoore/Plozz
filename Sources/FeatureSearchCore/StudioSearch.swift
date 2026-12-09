import CoreModels
import CoreNetworking

enum StudioSearch {
    private struct Route {
        let libraryID: String
        let studio: LibraryStudio
        var offset = 0
    }

    /// Use the ordinary per-account search budget, sharing it between matching
    /// library credits rather than exhausting the first studio's filmography.
    static func movies(query: LibrarySearchQuery, accountID: String, provider: any LibraryStudioProviding,
                       scope: LibraryMatchScope, limit: Int,
                       current: @MainActor @Sendable () -> Bool) async throws -> [MediaItem] {
        func checkCurrent() async throws {
            try Task.checkCancellation()
            guard await current() else { throw CancellationError() }
        }
        var failure: AppError?
        func record(_ error: Error) throws {
            if error is CancellationError { throw error }
            let reason = error as? AppError ?? .unknown("")
            if reason.deniesLibraryAccess || reason.interruptsAccountReads { throw reason }
            failure = reason
            PlozzLog.networking.debug("Could not read studio credits in a search library.")
        }
        try await checkCurrent()
        var libraryRoutes: [[Route]] = []
        for library in try await provider.studioLibraries()
            where [.movie, .mixedLibrary, .video].contains(library.kind)
                && !library.isMusic && !library.isServerCollectionDirectory
                && scope.allows(accountID: accountID, libraryID: library.id) {
            try await checkCurrent()
            do {
                var seen = Set<String>()
                let studios = try await provider.movieStudios(matching: query.text, in: library.id)
                libraryRoutes.append(studios.filter {
                    !$0.id.isEmpty && query.matchesCreditName($0.name) && seen.insert($0.id).inserted
                }.map { Route(libraryID: library.id, studio: $0) })
            } catch { try record(error) }
        }
        var items: [MediaItem] = []
        var seen = Set<String>()
        // Bound both returned movies and requests, even for overlapping studios
        // or servers that supply one item per page.
        var routes = SearchViewModel.interleave(libraryRoutes)
        var requestsLeft = limit
        while !routes.isEmpty, items.count < limit, requestsLeft > 0 {
            let count = max(1, (limit - items.count) / routes.count)
            var next: [Route] = []
            for var route in routes {
                guard items.count < limit, requestsLeft > 0 else { break }
                try await checkCurrent()
                requestsLeft -= 1
                do {
                    let page = try await provider.studioMovies(route.studio, in: route.libraryID,
                        page: .init(startIndex: route.offset, limit: count))
                    try await checkCurrent()
                    guard page.startIndex == route.offset, page.items.count <= count, !page.hasMore || page.endIndex > route.offset,
                          page.items.allSatisfy({ $0.kind == .movie && !$0.isPersonalVideo && $0.libraryID == route.libraryID })
                    else { throw AppError.invalidResponse }
                    for movie in page.items where seen.insert(movie.id).inserted {
                        items.append(movie.taggingSource(accountID))
                    }
                    if page.hasMore {
                        route.offset = page.endIndex
                        next.append(route)
                    }
                } catch { try record(error) }
            }
            routes = next
        }
        if items.isEmpty, let failure { throw failure }
        return items
    }
}

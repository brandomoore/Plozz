import CoreModels
import Foundation

extension JellyfinProvider: LibraryStudioProviding {
    public func movieStudios(matching query: String, in libraryID: String) async throws -> [LibraryStudio] {
        try Task.checkCancellation()
        let prefix = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty, Self.validStudioItemID(libraryID) else { return [] }

        var matches: [LibraryStudio] = []
        var seen = Set<String>()
        var start = 0
        let limit = 8
        for _ in 0..<3 {
            let page: JellyfinStudioPage<NamedReferenceDto>
            do {
                page = try await client.studioNames(userID: session.userID, libraryID: libraryID,
                                                    prefix: prefix, start: start, limit: limit)
            } catch AppError.notFound {
                try Task.checkCancellation()
                return []
            }
            try Task.checkCancellation()
            guard page.StartIndex.map({ $0 == start }) != false, page.Items.count <= limit else {
                throw AppError.invalidResponse
            }
            for row in page.Items {
                guard row.Type == "Studio", let id = row.Id, Self.validStudioItemID(id),
                      let name = row.Name, name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil,
                      seen.insert(id).inserted else { continue }
                let studio = LibraryStudio(id: id, name: name)
                // A studio record is not proof of an accessible movie in this folder.
                let proof = try await studioMovies(studio, in: libraryID, page: .init(limit: 1))
                if !proof.items.isEmpty { matches.append(studio) }
                if matches.count == limit { break }
            }
            start += page.Items.count
            // Emby can return TotalRecordCount=0 alongside a nonempty studio page.
            if matches.count == limit || page.Items.isEmpty { break }
            if let total = page.TotalRecordCount, total > 0 {
                if start >= total { break }
            } else if page.Items.count < limit { break }
        }
        try Task.checkCancellation()
        return matches.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    public func studioMovies(_ studio: LibraryStudio, in libraryID: String, page: PageRequest) async throws -> MediaPage {
        try Task.checkCancellation()
        let start = page.startIndex, limit = min(page.limit, 100)
        guard start >= 0, limit > 0, start <= Int.max - limit, page.filters.isEmpty,
              page.sort.field != .random, page.sort.field != .lastEpisodeDateAdded,
              Self.validStudioItemID(libraryID), Self.validStudioItemID(studio.id),
              !studio.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError.invalidResponse }
        let response = try await client.studioMovies(userID: session.userID, libraryID: libraryID, studioID: studio.id,
                                                     page: page, limit: limit)
        try Task.checkCancellation()
        let rows = response.Items
        guard response.StartIndex.map({ $0 == start }) != false, rows.count <= limit,
              let total = response.TotalRecordCount, total >= 0,
              rows.isEmpty ? start >= total : start + rows.count <= total else { throw AppError.invalidResponse }

        var seen = Set<String>()
        let candidates = rows.filter { row in
            row.Type == "Movie" && Self.validStudioItemID(row.Id) && row.Name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                && row.Studios?.contains(where: { $0.Id == studio.id && $0.Name == studio.name }) == true
                && seen.insert(row.Id).inserted
        }
        // A movie's immediate parent is often a physical folder, not the user-view ID.
        // Verify those ancestors in small batches without changing the server's sort order.
        var items: [MediaItem] = []
        for lower in stride(from: 0, to: candidates.count, by: 4) {
            try Task.checkCancellation()
            let batch = candidates[lower..<min(lower + 4, candidates.count)]
            let verified = try await withThrowingTaskGroup(of: String?.self) { group in
                var ids = Set<String>()
                for row in batch {
                    if row.ParentId == libraryID { ids.insert(row.Id); continue }
                    let id = row.Id
                    group.addTask {
                        try Task.checkCancellation()
                        return try await client.studioMovie(id, belongsTo: libraryID, userID: session.userID) ? id : nil
                    }
                }
                for try await id in group { if let id { ids.insert(id) } }
                return ids
            }
            items += batch.filter { verified.contains($0.Id) }.map { map(item: $0).taggingLibrary(libraryID) }
        }
        try Task.checkCancellation()
        // A broadened filter's total and offsets cannot describe the verified subset.
        return MediaPage(items: items, startIndex: start, totalCount: items.count == rows.count ? total : start + items.count)
    }

    private static func validStudioItemID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

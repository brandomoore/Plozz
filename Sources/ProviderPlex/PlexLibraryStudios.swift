import CoreModels
import Foundation

extension PlexProvider: LibraryStudioProviding {
    public func movieStudios(matching query: String, in libraryID: String) async throws -> [LibraryStudio] {
        try Task.checkCancellation()
        let prefix = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty, let sectionID = Int(libraryID), sectionID > 0, String(sectionID) == libraryID else { return [] }

        var matches: [LibraryStudio] = []
        var seen = Set<String>()
        var start = 0
        let limit = 8
        for _ in 0..<3 {
            let page: PlexMediaContainer
            do {
                page = try await client.studioPage(sectionID: libraryID, value: prefix, prefix: true,
                                                   start: start, limit: limit)
            } catch AppError.notFound {
                try Task.checkCancellation()
                return []
            }
            try Task.checkCancellation()
            let rows = page.Directory ?? []
            let total = try Self.studioPageTotal(page, count: rows.count, start: start, limit: limit)
            for row in rows {
                guard let name = row.title,
                      name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil,
                      seen.insert(name).inserted else { continue }
                // The facet's key can be doubly percent-encoded. The exact filter
                // takes its literal credited title, not a slug or the directory key.
                let studio = LibraryStudio(id: name, name: name)
                let proof = try await studioMovies(studio, in: libraryID, page: .init(limit: 1))
                if !proof.items.isEmpty { matches.append(studio) }
                if matches.count == limit { break }
            }
            start += rows.count
            if matches.count == limit || start >= total { break }
        }
        try Task.checkCancellation()
        return matches.sorted { $0.name < $1.name }
    }

    public func studioMovies(_ studio: LibraryStudio, in libraryID: String, page: PageRequest) async throws -> MediaPage {
        try Task.checkCancellation()
        let start = page.startIndex, limit = min(page.limit, 100)
        guard start >= 0, limit > 0, start <= Int.max - limit, page.filters.isEmpty,
              page.sort.field != .random, page.sort.field != .lastEpisodeDateAdded,
              let sectionID = Int(libraryID), sectionID > 0, String(sectionID) == libraryID,
              studio.id == studio.name, !studio.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw AppError.invalidResponse }
        let response = try await client.studioPage(sectionID: libraryID, value: studio.name, prefix: false,
                                                   start: start, limit: limit, sort: page.sort)
        try Task.checkCancellation()
        let rows = response.Metadata ?? []
        let total = try Self.studioPageTotal(response, count: rows.count, start: start, limit: limit)
        var seen = Set<String>()
        let items: [MediaItem] = rows.compactMap { row in
            guard row.type == "movie", row.studio == studio.name,
                  row.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  let id = row.ratingKey, !id.isEmpty,
                  response.librarySectionID.map({ $0 == sectionID }) != false,
                  (row.librarySectionID ?? response.librarySectionID) == sectionID,
                  seen.insert(id).inserted else { return nil }
            return map(metadata: row, libraryID: libraryID)
        }
        // Discard the server's potentially unfiltered total rather than spin over unrelated rows.
        return MediaPage(items: items, startIndex: start, totalCount: items.count == rows.count ? total : start + items.count)
    }

    private static func studioPageTotal(_ page: PlexMediaContainer, count: Int, start: Int, limit: Int) throws -> Int {
        guard page.offset == start, page.size == count, count <= limit, let total = page.totalSize, total >= 0,
              count == 0 ? start >= total : start + count <= total else { throw AppError.invalidResponse }
        return total
    }
}

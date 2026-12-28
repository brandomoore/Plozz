import Foundation

/// Only providers whose video catalog carries freeform title tags participate.
/// A candidate page can be sparse: its cursor counts server records, not matches.
public protocol MediaTagProviding: MediaProvider {
    func tagCandidates(_ tag: String, in libraryID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage
}

public extension MediaTagProviding {
    func tagCandidates(_ tag: String, in libraryID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        try await items(in: libraryID, kind: kind, page: page)
    }

    func taggedPage(_ tag: String, in libraryID: String, kind: MediaItemKind, start: Int, limit: Int) async throws -> HomeRowPage {
        guard start >= 0, limit > 0, start < Int.max - limit,
              !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError.invalidResponse }
        try Task.checkCancellation()
        let request = PageRequest(startIndex: start, limit: limit)
        let page = try await tagCandidates(tag, in: libraryID, kind: kind, page: request)
        guard page.startIndex == start, page.items.count <= limit else { throw AppError.invalidResponse }
        let raw = try HomeRowPage(page)
        var matches: [MediaItem] = []
        for item in raw.items {
            try Task.checkCancellation()
            guard item.kind == .movie || item.kind == .series,
                  item.tags.contains(where: {
                      $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(tag) == .orderedSame
                  }) else { continue }
            matches.append(item)
        }
        return HomeRowPage(items: matches, nextOffset: raw.nextOffset)
    }
}

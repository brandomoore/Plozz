import Foundation

public protocol LibraryItemBatchProviding: MediaProvider {
    /// Request at most 50 distinct IDs for one authenticated viewer. Results can omit missing
    /// items and arrive in any order.
    func libraryItems(ids: [String]) async throws -> [MediaItem]
}

public protocol DownloadVersionBatchProviding: LibraryItemBatchProviding {
    func downloadVersionItem(id: String) async throws -> MediaItem
    func downloadVersionItems(ids: [String]) async throws -> [MediaItem]
}

public extension DownloadVersionBatchProviding {
    func downloadVersionItem(id: String) async throws -> MediaItem { try await item(id: id) }
}

public protocol LibraryCatalogCandidateProviding: MediaProvider {
    func libraryCandidates(for items: [MediaItem], kind: MediaItemKind, excludingLibraries: [String]) async throws -> [MediaItem]
}

public extension MediaItem {
    var catalogLookupTitles: [String] {
        var titles: [String] = []
        for value in [title, originalTitle].compactMap({ $0 }) {
            let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !term.isEmpty && !titles.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
                titles.append(term)
            }
        }
        return titles
    }
}

import Foundation

/// Optional exact-ID browsing transport. Each provider remains bound to one
/// authenticated server viewer; callers must never combine accounts in a batch.
public protocol LibraryItemBatchProviding: MediaProvider {
    /// Fresh native cards, including identity, artwork and server watch state.
    /// Missing items may be omitted and response order is unspecified. Request
    /// at most 50 distinct IDs; failures throw rather than masquerading as misses.
    /// This must not discover playback inventory or probe media.
    func libraryItems(ids: [String]) async throws -> [MediaItem]
}

/// Exact file metadata requested by the download chooser, not by browsing cards.
public protocol DownloadVersionBatchProviding: LibraryItemBatchProviding {
    func downloadVersionItem(id: String) async throws -> MediaItem
    func downloadVersionItems(ids: [String]) async throws -> [MediaItem]
}

public extension DownloadVersionBatchProviding {
    func downloadVersionItem(id: String) async throws -> MediaItem { try await item(id: id) }
}

/// Suggest viewer-scoped local records for up to 20 catalog titles of one kind.
/// The caller still verifies identity, library visibility and playback access.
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

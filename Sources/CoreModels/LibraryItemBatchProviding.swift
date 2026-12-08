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

/// A library can suggest local records for a page of catalog titles in one
/// request. A title hit is not proof of identity or playback access.
public protocol LibraryTitleBatchProviding: MediaProvider {
    func libraryCandidates(titles: [String], kind: MediaItemKind) async throws -> [MediaItem]
}

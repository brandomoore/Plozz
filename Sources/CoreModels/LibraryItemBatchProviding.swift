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

/// Exact metadata batches include the same physical file versions as per-item
/// detail. Only these providers can use a card batch as a download inventory.
public protocol DownloadVersionBatchProviding: LibraryItemBatchProviding {}

/// A library can suggest local records for a page of catalog titles in one
/// request. A title hit is not proof of identity or playback access.
public protocol LibraryTitleBatchProviding: MediaProvider {
    func libraryCandidates(titles: [String], kind: MediaItemKind) async throws -> [MediaItem]
}

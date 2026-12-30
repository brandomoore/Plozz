import Foundation

/// A successful return means the server queued the refresh, not that fresh metadata is available.
public protocol MetadataRefreshing: Sendable {
    func refreshMetadata(itemID: String) async throws
}

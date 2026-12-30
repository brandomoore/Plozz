import Foundation

/// Requests made as the signed-in server user and selected server profile.
public protocol MediaRequestProviding: MediaProvider {
    func mediaRequestsAllowed() async throws -> Bool
    func searchRequestMedia(_ query: String) async throws -> [MediaItem]
    func mediaRequestAvailability(for item: MediaItem) async throws -> MediaRequestAvailability
    func submitMediaRequest(
        for item: MediaItem, seasons: [Int]?,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async throws -> MediaAvailabilityStatus
}

import CoreModels
import Foundation
import MetadataKit

public typealias OnlineTrailerResolving = @Sendable (MediaItem) async -> [MediaItem]

public typealias PlayableTrailerResolving = @Sendable ([String]) async -> String?

enum OnlineTrailerSource {
    static func trailers(for item: MediaItem, limit: Int = 6) async -> [MediaItem] {
        await DetailMetadataResolver(providerConfig: { .resolved() })
            .trailers(for: item, limit: limit)
    }
}

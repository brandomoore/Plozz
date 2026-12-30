import Foundation
import CoreModels

public protocol ExternalRatingsProviding: Sendable {
    func ratings(for item: MediaItem) async -> [ExternalRating]
}

public protocol CachedExternalRatingsProviding: ExternalRatingsProviding {
    func cachedRatings(for item: MediaItem) async -> [ExternalRating]?
}

public struct DisabledRatingsProvider: ExternalRatingsProviding {
    public init() {}
    public func ratings(for item: MediaItem) async -> [ExternalRating] { [] }
}
